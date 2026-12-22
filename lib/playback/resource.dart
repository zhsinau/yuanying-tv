import 'dart:convert';

/// Durable identity never contains a CDN URL, account token or extraction code.
class ResourceIdentity {
  final String shareId, fileId;
  ResourceIdentity(this.shareId, this.fileId) {
    if (!RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(shareId) || fileId.isEmpty) {
      throw ArgumentError('Share and file identity are required');
    }
  }
  String get id =>
      'quark:${Uri.encodeComponent(shareId)}:${Uri.encodeComponent(fileId)}';
  static String shareIdFrom(Uri uri) {
    if (uri.scheme != 'https' ||
        uri.host != 'pan.quark.cn' ||
        uri.pathSegments.length != 2 ||
        uri.pathSegments.first != 's') {
      throw const FormatException('Unsupported share');
    }
    final id = uri.pathSegments[1];
    if (!RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(id))
      throw const FormatException('Invalid share');
    return id;
  }
}

class ShareCandidate {
  final String shareId, name, password, source;
  final DateTime? sourceTime;
  const ShareCandidate(
      {required this.shareId,
      required this.name,
      this.password = '',
      this.source = '',
      this.sourceTime});
  Uri get uri => Uri.https('pan.quark.cn', '/s/$shareId');
  // Different extraction codes cannot share a validation decision.
  String get checkKey => jsonEncode([shareId, password]);
  Map<String, dynamic> toJson() => {
        'shareId': shareId,
        'name': name,
        'password': password,
        'source': source,
        'sourceTime': sourceTime?.toIso8601String()
      };
  factory ShareCandidate.fromJson(Map<String, dynamic> d) => ShareCandidate(
      shareId: d['shareId'],
      name: d['name'],
      password: d['password'] ?? '',
      source: d['source'] ?? '',
      sourceTime: DateTime.tryParse(d['sourceTime'] ?? ''));
}

class ShareFile {
  final ShareCandidate share;
  final String id, parentId, name;
  final int size;
  final int videoWidth, videoHeight;
  final bool directory;
  final DateTime? modified;
  final String path;
  final double duration;
  final bool accountOwned;
  final ResourceProvenance? provenance;
  final List<String> ancestorFids;
  const ShareFile(
      {required this.share,
      required this.id,
      required this.parentId,
      required this.name,
      required this.size,
      this.videoWidth = 0, this.videoHeight = 0,
      this.directory = false,
      this.modified,
      String? path,
      this.duration = 0,
      this.accountOwned = false,
      this.provenance,
      this.ancestorFids = const []})
      : path = path ?? name;
  ResourceIdentity get identity =>
      ResourceIdentity(accountOwned ? 'owned' : share.shareId, id);
  /// Presentation equivalence only; separate share identities remain available
  /// internally for transport failover. Preserve filename, bytes and duration.
  bool sameLogicalRelease(ShareFile other) => identity.id == other.identity.id ||
      size > 0 && duration > 0 && size == other.size &&
      duration == other.duration &&
      name.trim().toLowerCase() == other.name.trim().toLowerCase() &&
      share.source == other.share.source &&
      _sourceTitle(share.name) == _sourceTitle(other.share.name);
  static String _sourceTitle(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode:true),'');
  bool get isVideo =>
      !directory &&
      RegExp(r'\.(mkv|mp4|m2ts|ts|avi|mov|webm)$', caseSensitive: false)
          .hasMatch(name);
}

/// Non-secret evidence journal. Tokens and signed URLs never belong here.
class ResourceProvenance {
  final String movieKey,
      movieYear,
      shareId,
      sourceTitle,
      movieParent,
      originalArchiveFid,
      savedArchiveFid,
      saveTaskId,
      unarchiveTaskId,
      scopeFid,
      generatedFid;
  const ResourceProvenance(
      {required this.movieKey,
      required this.movieYear,
      required this.shareId,
      required this.sourceTitle,
      required this.movieParent,
      required this.originalArchiveFid,
      required this.savedArchiveFid,
      required this.saveTaskId,
      required this.unarchiveTaskId,
      required this.scopeFid,
      required this.generatedFid});
  bool get continuous =>
      [
        shareId,
        originalArchiveFid,
        savedArchiveFid,
        saveTaskId,
        unarchiveTaskId,
        scopeFid,
        generatedFid
      ].every((s) => s.isNotEmpty) &&
      generatedFid != scopeFid;
  Map<String, dynamic> toJson() => {
        'movieKey': movieKey,
        'movieYear': movieYear,
        'shareId': shareId,
        'sourceTitle': sourceTitle,
        'movieParent': movieParent,
        'originalArchiveFid': originalArchiveFid,
        'savedArchiveFid': savedArchiveFid,
        'saveTaskId': saveTaskId,
        'unarchiveTaskId': unarchiveTaskId,
        'scopeFid': scopeFid,
        'generatedFid': generatedFid
      };
  factory ResourceProvenance.fromJson(Map d) => ResourceProvenance(
      movieKey: d['movieKey'] ?? '',
      movieYear: d['movieYear'] ?? '',
      shareId: d['shareId'] ?? '',
      sourceTitle: d['sourceTitle'] ?? '',
      movieParent: d['movieParent'] ?? '',
      originalArchiveFid: d['originalArchiveFid'] ?? '',
      savedArchiveFid: d['savedArchiveFid'] ?? '',
      saveTaskId: d['saveTaskId'] ?? '',
      unarchiveTaskId: d['unarchiveTaskId'] ?? '',
      scopeFid: d['scopeFid'] ?? '',
      generatedFid: d['generatedFid'] ?? '');
}

class PlaybackFailure implements Exception {
  final String kind;
  const PlaybackFailure(this.kind);
  String get message => switch (kind) {
        'AUTH_REQUIRED' => '夸克未登录或登录已失效，请到 设置 → 账号与服务 登录',
        'PLAYER_UNAVAILABLE' => '请先安装 Just Player 播放器',
        'CANCELLED' => '已取消',
        'LINK_BAD' || 'RESOURCE_GONE' || 'SHARE_NOT_FOUND' => '资源目录或文件已失效，请选择其他来源',
        'DIRECTORY_PARTIAL' => '目录尚未完整读取，请刷新后重试',
        'NETWORK_FAILED' || 'NETWORK_TIMEOUT' || 'BODY_INTERRUPTED' || 'TIMEOUT' || 'VERIFY_UNAVAILABLE' => '网络检查暂未完成，请稍后重试',
        'PREFLIGHT_TIMEOUT' => '本次播放准备已超时，请稍后重试',
        'ADDRESS_EXPIRED' => '播放地址已失效，请重试获取地址',
        'ARCHIVE_PRECHECK_NETWORK' => '提交前网络检查失败，尚未提交新的云端任务',
        'RESOLVE_FAILED' => '暂未取得播放地址，请重试或重新核实片源',
        'RANGE_FAILED' || 'FILE_SIZE_UNKNOWN' => '媒体文件身份、长度或Range响应校验未通过',
        'MEDIA_HEADER_INVALID' || 'UNSUPPORTED_MEDIA' => '文件未通过媒体格式检查',
        'LINK_LOCKED' => '分享访问失败，请核对访问权限或提取码',
        'NO_SOURCE' => '还没有设置搜索来源，请到 设置 → 账号与服务 填写 PanSou 地址',
        'NO_MATCH' => '未找到匹配的正式片源',
        'ARCHIVE_TASK_PENDING' => '云解压任务仍在处理中，请稍后重试',
        'ARCHIVE_NOT_PROCESSED' => '尚未处理，未提交新任务',
        'ARCHIVE_OUTPUT_PENDING' => '云端任务已完成，输出目录暂不可见，等待核实',
        'ARCHIVE_BUSY' => '另一个云解压任务正在处理，请稍后重试',
        'ARCHIVE_BATCH_PAUSED' => '此项提交保护尚未核实，未重新提交；已完成结果仍可使用',
        'ARCHIVE_RETRY_EXHAUSTED' => '隔离重试仍未取得可靠回执，已用完本次重试机会；其他独立文件可继续核实',
        'ARCHIVE_ATTEMPT_RECORD_MISSING' => '任务记录损坏或缺失，已停止云端提交，保留现有结果',
        'ARCHIVE_SCOPE_UNCERTAIN' => '新目录回执待核实，未继续转存或解压',
        'ARCHIVE_SCOPE_EVIDENCE_MISSING' => '历史目录创建回执缺失，已保留保护状态；不会重新创建目录',
        'ARCHIVE_SCOPE_RECOVERY_USED' => '一次独立目录恢复机会已使用；仅可核实已有任务，不会再次创建目录',
        'ARCHIVE_SCOPE_RECOVERY_INELIGIBLE' => '无法证明符合独立目录恢复条件，未提交恢复',
        'ARCHIVE_SCOPE_RECOVERY_GUARD_CONFLICT' => '账户保护记录与恢复任务不一致，已停止',
        'ARCHIVE_SCOPE_LIST_INVALID' || 'ARCHIVE_SCOPE_LIST_INCOMPLETE' || 'ARCHIVE_SCOPE_LIST_UNSTABLE' => '目录列表证据不完整，已停止提交，待核实',
        'ARCHIVE_SCOPE_PARENT_CONFLICT' || 'ARCHIVE_SCOPE_DUPLICATE_FID' => '目录身份或归属证据冲突，已停止提交',
        'ARCHIVE_BUSINESS_REJECTED' => '夸克明确拒绝了本次提交，已保留任务记录',
        'ARCHIVE_PENDING_REVIEW' ||
        'ARCHIVE_SUBMISSION_UNCERTAIN' =>
          '本应用未取得云端任务回执，已停止重复提交；这不是夸克待确认通知',
        'ARCHIVE_PREVIEW_UNSUPPORTED' => '该压缩包暂不能自动云解压，请在夸克中查看',
        'ARCHIVE_TASK_FAILED' => '云端任务处理失败，可单独核实此项',
        'ARCHIVE_SAVE_AMBIGUOUS' || 'ARCHIVE_RECEIPT_CONFLICT' => '转存回执或文件身份尚无法确认，已停止重复提交',
        'ARCHIVE_TASK_MISSING' => '云端提交结果待核实，未重复提交',
        _ => '资源处理未完成，请稍后重试',
      };
  @override
  String toString() => 'PlaybackFailure($kind)';
}
