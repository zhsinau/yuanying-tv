package com.leanbitlab.evidence;
import org.junit.Test;
import org.json.JSONObject;
import static org.junit.Assert.*;
@org.junit.runner.RunWith(org.robolectric.RobolectricTestRunner.class)
@org.robolectric.annotation.Config(sdk=28,manifest=org.robolectric.annotation.Config.NONE)
public class SmartStateExportTest {
 @Test public void projectionNeverIncludesSecretsOrFullUrls()throws Exception{
  JSONObject raw=new JSONObject().put("file","private-file").put("label","4K DV https://example.invalid/item?token=hidden credential").put("cookie","secret").put("bytes",99);
  JSONObject safe=SmartStateExport.fields(raw,"file","label","bytes");
  assertEquals(20,safe.getString("file").length());assertFalse(safe.toString().contains("private-file"));assertFalse(safe.toString().contains("token=hidden"));assertFalse(safe.has("cookie"));assertEquals(99,safe.getInt("bytes"));
 }
 @Test public void fixedRouteRemainsShellReadOnly(){
  FaultExportProvider.checkParts(2000,"r","/smart-state",null);
  for(String[] v:new String[][]{{"0","r","/smart-state"},{"2000","w","/smart-state"},{"2000","r","/smart-state/../files"}}){try{FaultExportProvider.checkParts(Integer.parseInt(v[0]),v[1],v[2],null);fail();}catch(SecurityException expected){}}
 }
}
