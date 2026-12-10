import 'package:comics/features/comic/presentation/comic_detail_page.dart';
import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:sentry_flutter/sentry_flutter.dart';

import 'copy_account.dart';

final accountSessionProvider = AsyncNotifierProvider<AccountSession, bool>(
  AccountSession.new,
);

class AccountSession extends AsyncNotifier<bool> {
  bool updating = false;

  @override
  Future<bool> build() async {
    return await accountKeychain.invokeMethod<String>('read') != null;
  }

  Future<void> changeSession({
    required String step,
    required Future<bool> Function() action,
  }) async {
    if (updating) return;
    updating = true;
    state = const AsyncLoading();
    try {
      final signedIn = await action();
      if (ref.mounted) state = AsyncData(signedIn);
    } catch (error, stack) {
      if (ref.mounted) state = AsyncError(accountMessage(error, step: step), stack);
    } finally {
      updating = false;
    }
  }

  Future<void> signIn({required String username, required String password}) =>
      changeSession(step: 'LOGIN', action: () async {
        final token = await ref.read(copyAccountApiProvider).login(
          username: username,
          password: password,
        );
        await accountKeychain.invokeMethod<void>('write', token);
        return true;
      });

  Future<void> signOut() => changeSession(step: 'LOGOUT', action: () async {
    await accountKeychain.invokeMethod<void>('delete');
    return false;
  });
}

String accountMessage(Object error, {required String step}) {
  if (error is AccountFieldError) {
    return '拷贝漫画返回的数据格式异常。\n[$step/FORMAT] ${error.message}';
  }
  if (error is PlatformException) {
    final status = error.details;
    return '无法访问钥匙串，请解锁设备后重试。\n[$step/KEYCHAIN]${status is int ? ' OSStatus $status' : ''}';
  }
  if (error is DioException) {
    final code = error.response?.statusCode;
    final detail = '[$step/REQUEST] ${error.type.name}${code == null ? '' : ' code=$code'}';
    if (code == 400 || code == 401 || code == 403) {
      return '账号验证失败，请检查账号和密码或重新登录。\n$detail';
    }
    if (code != null) return '拷贝漫画服务返回 $code，请稍后重试。\n$detail';
    return '账号请求失败，请重试。\n$detail';
  }
  return '无法读取账号数据，请稍后重试。\n[$step/UNEXPECTED] ${error.runtimeType}';
}

final accountListProvider = FutureProvider.autoDispose.family((
  ref,
  ({AccountList list, int offset}) query,
) async {
  // Recreate the page request for each sign-in, even at the same offset.
  final signedIn = await ref.watch(accountSessionProvider.future);
  if (!ref.mounted || !signedIn) throw '请登录拷贝漫画账号';
  final api = ref.read(copyAccountApiProvider);
  final String? token;
  try {
    token = await accountKeychain.invokeMethod<String>('read');
  } catch (error) {
    throw accountMessage(error, step: '${query.list.step}-SESSION');
  }
  if (token == null) throw '设备上未找到登录信息，请重新登录。\n[${query.list.step}/SESSION]';
  try {
    return await api.loadPage(list: query.list, token: token, offset: query.offset);
  } catch (error) {
    throw accountMessage(error, step: query.list.step);
  }
});

class CopyAccountPage extends HookConsumerWidget {
  const CopyAccountPage({this.initialList = AccountList.favorites, super.key});
  final AccountList initialList;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return CupertinoPageScaffold(
      navigationBar: const CupertinoNavigationBar(middle: Text('拷贝漫画账号')),
      child: SafeArea(
        child: SentryMask(ref.watch(accountSessionProvider).when(
          loading: () => const Center(child: CupertinoActivityIndicator()),
          error: (error, _) => AccountRetry(
            message: error is String ? error : accountMessage(error, step: 'SESSION'),
            onRetry: () => ref.invalidate(accountSessionProvider),
          ),
          data: (signedIn) => signedIn
              ? AccountBookshelf(initialList: initialList)
              : const AccountSignInForm(),
        )),
      ),
    );
  }
}

class AccountSignInForm extends HookConsumerWidget {
  const AccountSignInForm({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final username = useTextEditingController();
    final password = useTextEditingController();
    useListenable(username);
    useListenable(password);
    final canSubmit = username.text.trim().isNotEmpty && password.text.isNotEmpty;
    void submit() {
      if (!canSubmit) return;
      FocusScope.of(context).unfocus();
      ref.read(accountSessionProvider.notifier).signIn(
        username: username.text.trim(),
        password: password.text,
      );
    }

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        const Text('登录后可查看拷贝漫画账号的收藏和阅读历史。'),
        const SizedBox(height: 20),
        CupertinoTextField(
          controller: username,
          placeholder: '拷贝漫画账号',
          autocorrect: false,
          textInputAction: TextInputAction.next,
        ),
        const SizedBox(height: 12),
        CupertinoTextField(
          controller: password,
          placeholder: '密码',
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          onSubmitted: (_) => submit(),
        ),
        const SizedBox(height: 20),
        CupertinoButton.filled(
          onPressed: canSubmit ? submit : null,
          child: const Text('登录'),
        ),
      ],
    );
  }
}

class AccountBookshelf extends HookConsumerWidget {
  const AccountBookshelf({required this.initialList, super.key});
  final AccountList initialList;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = useState(initialList);
    final list = selected.value;
    final offset = useState(0);
    final page = accountListProvider((list: list, offset: offset.value));
    return Column(
      children: [
        CupertinoSlidingSegmentedControl<AccountList>(
          groupValue: list,
          children: {for (final item in AccountList.values) item: Text(item.label)},
          onValueChanged: (item) {
            if (item == null || item == list) return;
            offset.value = 0;
            selected.value = item;
          },
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            CupertinoButton(
              onPressed: () => ref.invalidate(page),
              child: Text('刷新${list.label}'),
            ),
            CupertinoButton(
              onPressed: ref.read(accountSessionProvider.notifier).signOut,
              child: const Text('退出登录'),
            ),
          ],
        ),
        Expanded(child: ref.watch(page).when(
          loading: () => const Center(child: CupertinoActivityIndicator()),
          error: (error, _) => AccountRetry(
            message: error is String ? error : accountMessage(error, step: list.step),
            onRetry: () => ref.invalidate(page),
          ),
          data: (result) => Column(children: [
            Expanded(child: result.entries.isEmpty
                ? Center(child: Text(list == AccountList.history ? '此页没有阅读记录' : '此页没有收藏的漫画'))
                : ListView.builder(
                    key: ValueKey((list, offset.value)),
                    itemCount: result.entries.length,
                    itemBuilder: (context, index) {
                      final entry = result.entries[index];
                      final comic = entry.comic;
                      return CupertinoListTile(
                        title: Text(comic.name),
                        subtitle: entry.lastChapter == null ? null : Text('读至 ${entry.lastChapter}'),
                        trailing: const CupertinoListTileChevron(),
                        onTap: () => Navigator.of(context).push<void>(
                          CupertinoPageRoute(builder: (_) => ComicDetailPage(
                            comicId: comic.pathWord,
                            cover: comic.cover,
                            heroTag: 'account-${comic.pathWord}',
                          )),
                        ),
                      );
                    },
                  )),
            Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
              CupertinoButton(
                onPressed: offset.value == 0
                    ? null
                    : () => offset.value -= list.pageSize,
                child: const Text('上一页'),
              ),
              Text('第 ${offset.value ~/ list.pageSize + 1} 页'),
              CupertinoButton(
                onPressed: offset.value + list.pageSize >= result.total
                    ? null
                    : () => offset.value += list.pageSize,
                child: const Text('下一页'),
              ),
            ]),
          ]),
        )),
      ],
    );
  }
}

class AccountRetry extends StatelessWidget {
  const AccountRetry({required this.message, required this.onRetry, super.key});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      Text(message, textAlign: TextAlign.center),
      CupertinoButton(onPressed: onRetry, child: const Text('重试')),
      CupertinoButton(
        onPressed: () => Clipboard.setData(ClipboardData(text: message)),
        child: const Text('复制错误详情'),
      ),
    ]),
  );
}
