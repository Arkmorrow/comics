import 'dart:convert';
import 'dart:math';

import 'package:comics/copy_manga/copy_manga.dart';
import 'package:comics/copy_manga/copy_manga_interceptor.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

const accountKeychain = MethodChannel('comics/copymanga-account');
const accountPageSize = 30;

enum AccountList {
  favorites('收藏', 'FAVORITES', '/api/v3/member/collect/comics', accountPageSize),
  history('阅读历史', 'HISTORY', '/api/v3/member/browse/comics', 21);

  const AccountList(this.label, this.step, this.path, this.pageSize);
  final String label;
  final String step;
  final String path;
  final int pageSize;
}

typedef AccountComic = ({ComicDto comic, String? lastChapter});

// Only static field paths from the account parser belong in diagnostics.
class AccountFieldError extends FormatException {
  const AccountFieldError(String field) : super(field);
}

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
      throw const AccountFieldError('results.token');
    }
    return token;
  }

  Future<({List<AccountComic> entries, int total})> loadPage({
    required AccountList list,
    required String token,
    required int offset,
  }) async {
    final response = await client.get<Map<String, dynamic>>(
      list.path,
      options: Options(headers: {'authorization': 'Token $token'}),
      queryParameters: {
        'limit': list.pageSize,
        'offset': offset,
        if (list == AccountList.history) 'platform': 3,
        if (list == AccountList.favorites) ...{
          'free_type': 1,
          'ordering': '-datetime_updated',
        },
      },
    );
    final data = response.data;
    if (data == null || data['list'] is! List) {
      throw const AccountFieldError('results.list');
    }
    if (data['total'] is! int) throw const AccountFieldError('results.total');
    final entries = <AccountComic>[];
    for (final row in data['list'] as List) {
      if (row is! Map<String, dynamic> || row['comic'] is! Map<String, dynamic>) {
        throw const AccountFieldError('results.list[].comic');
      }
      final entry = row['comic'] as Map<String, dynamic>;
      final name = entry['name'];
      final pathWord = entry['path_word'];
      final cover = entry['cover'];
      if (name is! String || name.isEmpty) {
        throw const AccountFieldError('comic.name');
      }
      if (pathWord is! String || pathWord.isEmpty) {
        throw const AccountFieldError('comic.path_word');
      }
      final chapter = row['last_chapter_name'];
      entries.add((
        comic: ComicDto(name: name, pathWord: pathWord, cover: cover is String ? cover : ''),
        lastChapter: list == AccountList.history && chapter is String && chapter.isNotEmpty
            ? chapter : null,
      ));
    }
    return (entries: entries, total: data['total'] as int);
  }
}
