import 'dart:convert';
import 'dart:typed_data';

import 'package:comics/copy_manga/copy_manga_interceptor.dart';
import 'package:comics/features/account/copy_account.dart';
import 'package:comics/features/account/copy_account_page.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

class AccountFixtureAdapter implements HttpClientAdapter {
  AccountFixtureAdapter({required this.respond});

  final Object Function(RequestOptions, String) respond;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final body = requestStream == null
        ? ''
        : await utf8.decoder.bind(requestStream).join();
    return ResponseBody.fromString(
      jsonEncode(respond(options, body)),
      200,
      headers: {Headers.contentTypeHeader: ['application/json']},
    );
  }

  @override
  void close({bool force = false}) {}
}

CopyAccountApi fixture({required Object Function(RequestOptions, String) respond}) {
  final client = Dio(BaseOptions(baseUrl: 'https://example.invalid'))
    ..interceptors.add(CopyMangaInterceptor())
    ..httpClientAdapter = AccountFixtureAdapter(respond: respond);
  addTearDown(() => client.close(force: true));
  return CopyAccountApi(client: client);
}

void main() {
  test('account diagnostics identify the step without exposing raw errors', () {
    final error = DioException(
      requestOptions: RequestOptions(path: '/', headers: {'authorization': 'secret'}),
      message: 'sensitive response',
      type: DioExceptionType.connectionTimeout,
    );
    final message = accountMessage(error, step: 'FAVORITES');
    expect(message, contains('[FAVORITES/REQUEST] connectionTimeout'));
    expect(message, isNot(contains('secret')));
    expect(message, isNot(contains('sensitive response')));
  });

  test('login form round-trips special characters and extracts the session', () async {
    final api = fixture(respond: (options, body) {
      expect(options.path, '/api/v3/login');
      expect(options.method, 'POST');
      final fields = Uri.splitQueryString(body);
      expect(fields['username'], '读者+1&2');
      expect(fields['salt'], matches(RegExp(r'^\d{4}$')));
      expect(utf8.decode(base64Decode(fields['password']!)), '密&+码-${fields['salt']}');
      return {'code': 200, 'results': {'token': 'fixture-session'}};
    });
    expect(await api.login(username: '读者+1&2', password: '密&+码'), 'fixture-session');
  });

  test('account bookshelf uses the session header and pagination offset', () async {
    final api = fixture(respond: (options, body) {
      expect(options.path, '/api/v3/member/collect/comics');
      expect(options.headers['authorization'], 'Token fixture-session');
      expect(options.queryParameters['offset'], accountPageSize);
      expect(options.uri.query, isNot(contains('fixture-session')));
      return {
        'code': 200,
        'results': {
          'list': [
            {
              'comic': {
                'name': '作品',
                'path_word': 'work',
                'cover': 'cover.jpg',
                'status': 1,
              },
            },
          ],
          'total': accountPageSize + 1,
        },
      };
    });
    final page = await api.loadPage(list: AccountList.favorites, token: 'fixture-session', offset: accountPageSize);
    expect(page.entries.single.comic.pathWord, 'work');
    expect(page.entries.single.comic.name, '作品');
    expect(page.entries.single.comic.cover, 'cover.jpg');
    expect(page.total, accountPageSize + 1);
  });

  test('an expired account is not displayed as an empty bookshelf', () async {
    final api = fixture(respond: (_, _) => {'code': 401, 'message': '请登录'});
    await expectLater(
      api.loadPage(list: AccountList.favorites, token: 'expired', offset: 0),
      throwsA(isA<DioException>().having((e) => e.response?.statusCode, 'status', 401)),
    );
  });

  test('history requests the account page and reads the last chapter from the row', () async {
    final api = fixture(respond: (options, _) {
      expect(options.path, '/api/v3/member/browse/comics');
      expect(options.method, 'GET');
      expect(options.headers['authorization'], 'Token fixture-session');
      expect(options.queryParameters, {'limit': 21, 'offset': 21, 'platform': 3});
      return {
        'code': 200,
        'results': {
          'list': [
            {
              'comic': {'name': '作品', 'path_word': 'work', 'status': 1, 'last_chapter_name': '第十话'},
              'last_chapter_name': '第三话',
            },
            {'comic': {'name': '另一部', 'path_word': 'another'}},
          ],
          'total': 23,
        },
      };
    });
    final page = await api.loadPage(list: AccountList.history, token: 'fixture-session', offset: 21);
    expect(page.entries.map((entry) => entry.comic.pathWord), ['work', 'another']);
    expect(page.entries.first.lastChapter, '第三话');
    expect(page.entries.last.lastChapter, isNull);
    expect(page.total, 23);
  });
}
