import 'dart:convert';
import 'dart:math';

import 'package:comics/copy_manga/copy_manga.dart';
import 'package:comics/copy_manga/copy_manga_interceptor.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

const accountKeychain = MethodChannel('comics/copymanga-account');
const accountPageSize = 30;

final copyAccountApiProvider = Provider((ref) {
  // Credential-bearing requests must stay out of Sentry, the console logger,
  // and the debug JSON recorder used for the public catalog.
  final dio = Dio(BaseOptions(
    baseUrl: copyMangaBaseUrl,
    connectTimeout: const Duration(seconds: 15),
    receiveTimeout: const Duration(seconds: 30),
    followRedirects: false,
    headers: {'accept': 'application/json'},
    validateStatus: (status) => status == 200,
  ))..interceptors.add(CopyMangaInterceptor());
  ref.onDispose(() => dio.close(force: true));
  return CopyAccountApi(client: dio);
});

class CopyAccountApi {
  const CopyAccountApi({required this.client});
  final Dio client;

  Future<String> login({
    required String username,
    required String password,
  }) async {
    final salt = 1000 + Random.secure().nextInt(9000);
    final response = await client.post<Map<String, dynamic>>(
      '/api/v3/login',
      queryParameters: {'platform': 3},
      options: Options(
        contentType: Headers.formUrlEncodedContentType,
        headers: {'authorization': 'Token'},
      ),
      data: {
        'username': username,
        'password': base64Encode(utf8.encode('$password-$salt')),
        'salt': salt.toString(),
        'authorization': 'Token ',
      },
    );
    final token = response.data?['token'];
    if (token is! String || token.trim().isEmpty) {
      throw const FormatException('登录响应缺少会话信息');
    }
    return token;
  }

  Future<({List<ComicDto> comics, int total})> favorites({
    required String token,
    required int offset,
  }) async {
    final response = await client.get<Map<String, dynamic>>(
      '/api/v3/member/collect/comics',
      options: Options(headers: {'authorization': 'Token $token'}),
      queryParameters: {
        'limit': accountPageSize,
        'offset': offset,
        'free_type': 1,
        'ordering': '-datetime_updated',
      },
    );
    final data = response.data;
    if (data == null || data['list'] is! List || data['total'] is! int) {
      throw const FormatException('账号书架响应格式异常');
    }
    final comics = <ComicDto>[];
    for (final row in data['list'] as List) {
      if (row is! Map<String, dynamic> || row['comic'] is! Map<String, dynamic>) {
        throw const FormatException('收藏条目格式异常');
      }
      final comic = ComicDto.fromJson(row['comic'] as Map<String, dynamic>);
      if (comic.pathWord.isEmpty || comic.name.isEmpty) {
        throw const FormatException('收藏条目缺少漫画信息');
      }
      comics.add(comic);
    }
    return (comics: comics, total: data['total'] as int);
  }
}
