import java.nio.file.*;
import java.util.*;
import jdk.internal.org.objectweb.asm.*;
import jdk.internal.org.objectweb.asm.tree.*;

/// Applies the two bounds to the pinned custom Media3 class without recompiling other methods.
class PatchMatroskaNal implements Opcodes {
  public static void main(String[] args) throws Exception {
    var clazz = new ClassNode();
    new ClassReader(Files.readAllBytes(Path.of(args[0]))).accept(clazz, 0);
    var method = clazz.methods.stream().filter(m -> m.name.equals("writeSampleData") &&
        m.desc.equals("(Landroidx/media3/extractor/ExtractorInput;Landroidx/media3/extractor/mkv/MatroskaExtractor$Track;IZ)I"))
        .reduce((a, b) -> { throw new IllegalStateException("Multiple sample methods"); }).orElseThrow();
    var stores = Arrays.stream(method.instructions.toArray()).filter(i -> i instanceof FieldInsnNode f &&
        f.getOpcode() == PUTFIELD && f.name.equals("sampleCurrentNalBytesRemaining") &&
        i.getPrevious() instanceof MethodInsnNode call && call.name.equals("readUnsignedIntToInt")).toList();
    if (stores.size() != 1) throw new IllegalStateException("Unexpected NAL length bytecode");
    var store = stores.get(0);
    var lengthCall = (MethodInsnNode) store.getPrevious();
    MethodInsnNode prefixRead = null;
    for (var i = lengthCall.getPrevious(); i != null; i = i.getPrevious()) {
      if (i instanceof MethodInsnNode call && call.name.equals("writeToTarget") &&
          call.desc.equals("(Landroidx/media3/extractor/ExtractorInput;[BII)V")) {
        prefixRead = call;
        break;
      }
    }
    if (prefixRead == null || !(prefixRead.getPrevious() instanceof VarInsnNode prefix) ||
        prefix.getOpcode() != ILOAD) throw new IllegalStateException("Unexpected NAL prefix bytecode");
    var prefixGuard = new InsnList();
    prefixGuard.add(new VarInsnNode(ILOAD, prefix.var));
    remaining(prefixGuard, clazz.name);
    method.instructions.insertBefore(prefixRead, prefixGuard);

    // Read the raw 32 bits so an unsigned value above INT_MAX takes the same
    // malformed-container path as other out-of-sample lengths.
    lengthCall.name = "readInt";
    var payloadGuard = new InsnList();
    payloadGuard.add(new InsnNode(DUP));
    remaining(payloadGuard, clazz.name);
    method.instructions.insertBefore(store, payloadGuard);
    clazz.methods.add(guard());
    var writer = new ClassWriter(ClassWriter.COMPUTE_MAXS);
    clazz.accept(writer);
    Files.write(Path.of(args[1]), writer.toByteArray());
  }

  private static void remaining(InsnList code, String owner) {
    code.add(new VarInsnNode(ILOAD, 3)); // size including any stripped prefix
    code.add(new VarInsnNode(ALOAD, 0));
    code.add(new FieldInsnNode(GETFIELD, owner, "sampleBytesRead", "I"));
    code.add(new InsnNode(ISUB));
    code.add(new MethodInsnNode(INVOKESTATIC, owner, "ltvCheckNalBound", "(II)V", false));
  }

  private static MethodNode guard() {
    var method = new MethodNode(ACC_PRIVATE | ACC_STATIC, "ltvCheckNalBound", "(II)V", null, null);
    var bad = new Label();
    var done = new Label();
    method.visitCode();
    method.visitVarInsn(ILOAD, 0);
    method.visitJumpInsn(IFLT, bad);
    method.visitVarInsn(ILOAD, 0);
    method.visitVarInsn(ILOAD, 1);
    method.visitJumpInsn(IF_ICMPLE, done);
    method.visitLabel(bad);
    method.visitFrame(F_SAME, 0, null, 0, null);
    method.visitLdcInsn("Matroska NAL length exceeds sample boundary");
    method.visitInsn(ACONST_NULL);
    method.visitMethodInsn(INVOKESTATIC, "androidx/media3/common/ParserException",
        "createForMalformedContainer", "(Ljava/lang/String;Ljava/lang/Throwable;)Landroidx/media3/common/ParserException;", false);
    method.visitInsn(ATHROW);
    method.visitLabel(done);
    method.visitFrame(F_SAME, 0, null, 0, null);
    method.visitInsn(RETURN);
    method.visitMaxs(0, 0);
    method.visitEnd();
    return method;
  }
}
