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

  Future<void> changeSession({required Future<bool> Function() action}) async {
    if (updating) return;
    updating = true;
    state = const AsyncLoading();
    try {
      final signedIn = await action();
      if (ref.mounted) state = AsyncData(signedIn);
    } catch (error, stack) {
      if (ref.mounted) state = AsyncError(accountMessage(error), stack);
    } finally {
      updating = false;
    }
  }

  Future<void> signIn({required String username, required String password}) =>
      changeSession(action: () async {
        final token = await ref.read(copyAccountApiProvider).login(
          username: username,
          password: password,
        );
        await accountKeychain.invokeMethod<void>('write', token);
        return true;
      });

  Future<void> signOut() => changeSession(action: () async {
    await accountKeychain.invokeMethod<void>('delete');
    return false;
  });
}

String accountMessage(Object error) {
  if (error is PlatformException) return '无法访问钥匙串，请解锁设备后重试';
  if (error is DioException) {
    final code = error.response?.statusCode;
    if (code == 400 || code == 401 || code == 403) {
      return '账号验证失败，请检查账号和密码或重新登录';
    }
    if (code != null) return '拷贝漫画服务返回 $code，请稍后重试';
    return '无法连接拷贝漫画，请检查网络后重试';
  }
  return '无法读取账号数据，请稍后重试';
}

final accountFavoritesProvider = FutureProvider.autoDispose.family((
  ref,
  int offset,
) async {
  // Recreate the page request for each sign-in, even at the same offset.
  final signedIn = await ref.watch(accountSessionProvider.future);
  if (!ref.mounted || !signedIn) throw '请登录拷贝漫画账号';
  final api = ref.read(copyAccountApiProvider);
  try {
    final token = await accountKeychain.invokeMethod<String>('read');
    if (token == null) throw const FormatException('缺少会话');
    return await api.favorites(token: token, offset: offset);
  } catch (error) {
    throw accountMessage(error);
  }
});

class CopyAccountPage extends HookConsumerWidget {
  const CopyAccountPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return CupertinoPageScaffold(
      navigationBar: const CupertinoNavigationBar(middle: Text('拷贝漫画账号')),
      child: SafeArea(
        child: SentryMask(ref.watch(accountSessionProvider).when(
          loading: () => const Center(child: CupertinoActivityIndicator()),
          error: (error, _) => AccountRetry(
            message: error is String ? error : accountMessage(error),
            onRetry: () => ref.invalidate(accountSessionProvider),
          ),
          data: (signedIn) => signedIn
              ? const AccountBookshelf()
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
        const Text('登录后可查看拷贝漫画账号收藏的作品。'),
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
  const AccountBookshelf({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final offset = useState(0);
    final page = accountFavoritesProvider(offset.value);
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            CupertinoButton(
              onPressed: () => ref.invalidate(page),
              child: const Text('刷新收藏'),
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
            message: error.toString(),
            onRetry: () => ref.invalidate(page),
          ),
          data: (result) => Column(children: [
            Expanded(child: result.comics.isEmpty
                ? const Center(child: Text('此页没有收藏的漫画'))
                : ListView.builder(
                    key: ValueKey(offset.value),
                    itemCount: result.comics.length,
                    itemBuilder: (context, index) {
                      final comic = result.comics[index];
                      return CupertinoListTile(
                        title: Text(comic.name),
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
                    : () => offset.value -= accountPageSize,
                child: const Text('上一页'),
              ),
              Text('第 ${offset.value ~/ accountPageSize + 1} 页'),
              CupertinoButton(
                onPressed: offset.value + accountPageSize >= result.total
                    ? null
                    : () => offset.value += accountPageSize,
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
    ]),
  );
}
