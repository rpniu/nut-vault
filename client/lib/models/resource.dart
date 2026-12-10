/// 与服务端接口对应的数据模型。
library;

/// 解析接口返回的时间字段，非法或缺失时返回 null。
DateTime? parseTime(Object? value) {
  if (value is! String || value.isEmpty) return null;
  return DateTime.tryParse(value);
}

/// 资源条目，对应 `GET /api/resources` 的 items。
class Resource {
  const Resource({
    required this.id,
    required this.type,
    required this.name,
    required this.path,
    required this.parentPath,
    this.kind,
    this.mime,
    this.size = 0,
    this.hash,
    this.tags = const [],
    this.encrypted = false,
    this.itemCount,
    this.createdAt,
    this.updatedAt,
  });

  final String id;

  /// 取值为 `file` 或 `dir`。
  final String type;
  final String name;
  final String path;
  final String parentPath;

  /// 文件类别：image、video、text、pdf、archive、other；目录为空。
  final String? kind;
  final String? mime;
  final int size;
  final String? hash;
  final List<String> tags;

  /// 是否为加密文件（压缩包）。
  final bool encrypted;

  /// 目录的直接子项数量，文件为 null。
  final int? itemCount;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  bool get isDir => type == 'dir';
  bool get isFile => type == 'file';

  factory Resource.fromJson(Map<String, dynamic> json) {
    return Resource(
      id: json['id'] as String? ?? '',
      type: json['type'] as String? ?? 'file',
      name: json['name'] as String? ?? '',
      path: json['path'] as String? ?? '/',
      parentPath: json['parent_path'] as String? ?? '/',
      kind: json['kind'] as String?,
      mime: json['mime'] as String?,
      size: (json['size'] as num?)?.toInt() ?? 0,
      hash: json['hash'] as String?,
      tags: (json['tags'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? const [],
      encrypted: json['encrypted'] as bool? ?? false,
      itemCount: (json['item_count'] as num?)?.toInt(),
      createdAt: parseTime(json['created_at']),
      updatedAt: parseTime(json['updated_at']),
    );
  }
}

/// 一次列表查询的结果。
class ResourcePage {
  const ResourcePage({
    required this.items,
    required this.nextCursor,
    required this.hasMore,
    required this.total,
  });

  final List<Resource> items;

  /// 下一页的游标，没有下一页时为 null。
  final String? nextCursor;
  final bool hasMore;
  final int total;

  factory ResourcePage.fromJson(Map<String, dynamic> json) {
    return ResourcePage(
      items: (json['items'] as List<dynamic>?)
              ?.map((e) => Resource.fromJson(e as Map<String, dynamic>))
              .toList() ??
          const [],
      nextCursor: json['next_cursor'] as String?,
      hasMore: json['has_more'] as bool? ?? false,
      total: (json['total'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 登录用户。
class User {
  const User({
    required this.id,
    required this.username,
    required this.role,
    this.mustChangePassword = false,
  });

  final int id;
  final String username;
  final String role;

  /// 是否待改密（决策 24）。为真时服务端只放行改密与登录态接口。
  final bool mustChangePassword;

  bool get isAdmin => role == 'admin';

  factory User.fromJson(Map<String, dynamic> json) {
    return User(
      id: (json['id'] as num?)?.toInt() ?? 0,
      username: json['username'] as String? ?? '',
      role: json['role'] as String? ?? 'user',
      mustChangePassword: json['must_change_password'] as bool? ?? false,
    );
  }
}

/// 登录响应：访问令牌、续期令牌与用户信息。
class AuthTokens {
  const AuthTokens({
    required this.accessToken,
    required this.refreshToken,
    this.user,
  });

  final String accessToken;
  final String refreshToken;
  final User? user;

  factory AuthTokens.fromJson(Map<String, dynamic> json) {
    final Object? rawUser = json['user'];
    return AuthTokens(
      accessToken: json['access_token'] as String? ?? '',
      refreshToken: json['refresh_token'] as String? ?? '',
      user: rawUser is Map<String, dynamic> ? User.fromJson(rawUser) : null,
    );
  }
}

/// 服务端健康检查结果。
class ServerHealth {
  const ServerHealth({
    required this.status,
    required this.version,
    required this.resourceCount,
    required this.pendingCount,
    required this.maxUploadBytes,
    required this.chunkSize,
  });

  final String status;
  final String version;
  final int resourceCount;
  final int pendingCount;
  final int maxUploadBytes;
  final int chunkSize;

  factory ServerHealth.fromJson(Map<String, dynamic> json) {
    return ServerHealth(
      status: json['status'] as String? ?? '',
      version: json['version'] as String? ?? '',
      resourceCount: (json['resource_count'] as num?)?.toInt() ?? 0,
      pendingCount: (json['pending_count'] as num?)?.toInt() ?? 0,
      maxUploadBytes: (json['max_upload_bytes'] as num?)?.toInt() ?? 0,
      chunkSize: (json['chunk_size'] as num?)?.toInt() ?? 0,
    );
  }
}


/// 压缩包内的一个条目。
class ArchiveEntryInfo {
  const ArchiveEntryInfo({
    required this.name,
    required this.size,
    required this.isDir,
    this.modifiedAt,
  });

  final String name;
  final int size;
  final bool isDir;
  final DateTime? modifiedAt;

  factory ArchiveEntryInfo.fromJson(Map<String, dynamic> json) {
    return ArchiveEntryInfo(
      name: json['name'] as String? ?? '',
      size: (json['size'] as num?)?.toInt() ?? 0,
      isDir: json['is_dir'] as bool? ?? false,
      modifiedAt: parseTime(json['modified_at']),
    );
  }
}

/// 压缩包的目录树。
class ArchiveInfo {
  const ArchiveInfo({
    required this.format,
    required this.encrypted,
    required this.entries,
    required this.totalEntries,
    required this.uncompressedSize,
  });

  /// 取值 zip、7z、rar。
  final String format;
  final bool encrypted;
  final List<ArchiveEntryInfo> entries;
  final int totalEntries;
  final int uncompressedSize;

  factory ArchiveInfo.fromJson(Map<String, dynamic> json) {
    return ArchiveInfo(
      format: json['format'] as String? ?? '',
      encrypted: json['encrypted'] as bool? ?? false,
      entries: (json['entries'] as List<dynamic>?)
              ?.map((e) => ArchiveEntryInfo.fromJson(e as Map<String, dynamic>))
              .toList() ??
          const [],
      totalEntries: (json['total_entries'] as num?)?.toInt() ?? 0,
      uncompressedSize: (json['uncompressed_size'] as num?)?.toInt() ?? 0,
    );
  }
}
