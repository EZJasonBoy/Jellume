import 'package:material_ui/material_ui.dart';

import '../core/ai_service.dart';
import '../core/api.dart';
import '../core/state.dart';
import '../l10n/strings.dart';
import '../player/translated_subtitles.dart';
import 'components.dart';
import 'settings_material.dart';
import 'tv_mode.dart';

class AiSettingsPage extends StatefulWidget {
  final AppState app;
  const AiSettingsPage({super.key, required this.app});
  @override
  State<AiSettingsPage> createState() => _AiSettingsPageState();
}

class _AiSettingsPageState extends State<AiSettingsPage> {
  late final store = AiSettings(widget.app);
  List<AiService>? services;
  final addFocus = FocusNode();
  final revokeFocus = FocusNode();

  @override
  void dispose() {
    addFocus.dispose();
    revokeFocus.dispose();
    super.dispose();
  }

  bool busy = false, failed = false;
  int bytes = 0;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final list = await store.load();
      if (mounted) {
        setState(() {
          services = list;
          failed = false;
        });
      }
      try {
        final size = await TranslationCache.size();
        if (mounted) setState(() => bytes = size);
      } catch (_) {
        // A missing cache directory should not block editing services.
      }
    } catch (_) {
      if (mounted) setState(() => failed = true);
    }
  }

  Future<bool> _trySave(Future<void> Function() write) async {
    if (busy) return false;
    setState(() => busy = true);
    try {
      await write();
      return true;
    } catch (_) {
      if (mounted) toast(context, context.tr('保存失败'));
      return false;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> save(List<AiService> next) async {
    if (await _trySave(() => store.save(next)) && mounted) {
      setState(() => services = next);
    }
  }

  Future<void> edit([AiService? old]) async {
    final result = await Navigator.push<({AiService? service})>(
      context,
      MaterialPageRoute(builder: (_) => _ServiceEditor(old)),
    );
    if (result == null || !mounted) return;
    final list = [...services!];
    final index = old == null ? list.length : list.indexOf(old);
    if (old != null) list.removeAt(index);
    if (result.service != null) list.insert(index, result.service!);
    await save(list);
  }

  Future<void> revoke() async {
    final removed = await _trySave(store.revoke);
    if (!mounted || !TvMode.of(context)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        tvRequestFocus(removed ? addFocus : revokeFocus);
      }
    });
  }

  Future<void> clear() async {
    if (!await _confirm(context, '清除翻译缓存') || !mounted) return;
    try {
      await TranslationCache.size(clear: true);
      if (mounted) setState(() => bytes = 0);
    } catch (_) {
      if (mounted) toast(context, context.tr('操作失败'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = services;
    return SettingsRoutePage(
      title: context.tr('AI 配置'),
      padding: const EdgeInsets.all(16),
      sliver: SliverList.list(
        children: [
          if (failed)
            TextButton(onPressed: load, child: Text(context.tr('重试'))),
          if (items == null && !failed || busy) const LinearProgressIndicator(),
          if (items != null) ...[
            _heading(context, 'API 服务'),
            SettingsGroup(
              divided: true,
              children: [
                for (final s in items)
                  ListTile(
                    title: Text(s.name),
                    subtitle: Text(s.model),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: busy ? null : () => edit(s),
                  ),
                ListTile(
                  autofocus: TvMode.of(context),
                  focusNode: addFocus,
                  leading: const Icon(Icons.add),
                  title: Text(context.tr('添加服务')),
                  onTap: busy ? null : () => edit(),
                ),
              ],
            ),
            _heading(context, 'AI 字幕翻译'),
            SettingsGroup(
              divided: true,
              children: [
                if (items.isNotEmpty)
                  GlassPicker<AiService>(
                    title: context.tr('翻译服务'),
                    options: {
                      for (final s in items) s: '${s.name} · ${s.model}',
                    },
                    value: items.first,
                    onChanged: (s) => save([s, ...items.where((v) => v != s)]),
                  ),
                if (store.revocableService(items) case final s?)
                  ListTile(
                    focusNode: revokeFocus,
                    title: Text(context.tr('撤销 AI 翻译授权')),
                    subtitle: Text('${s.name} · ${s.model}\n${s.baseAddress}'),
                    onTap: busy ? null : revoke,
                  ),
                GlassPicker<String>(
                  title: context.tr('默认目标语言'),
                  options: {
                    for (final lang in translationLanguages) lang: lang,
                  },
                  value: store.target,
                  onChanged: (v) async {
                    final ok = await store.setTarget(v);
                    if (!mounted) return;
                    setState(() {});
                    if (!ok) toast(this.context, this.context.tr('保存失败'));
                  },
                ),
                ListTile(
                  title: Text(context.tr('清除翻译缓存')),
                  subtitle: Text(
                    '${(bytes / 1024 / 1024).toStringAsFixed(2)} MB',
                  ),
                  onTap: clear,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

Widget _heading(BuildContext context, String title) => Padding(
  padding: const EdgeInsets.fromLTRB(12, 20, 12, 10),
  child: Text(
    context.tr(title),
    style: Theme.of(context).textTheme.titleMedium,
  ),
);

Future<bool> confirmAiTranslation(BuildContext context, AiService service) =>
    _confirm(
      context,
      '允许发送字幕进行 AI 翻译？',
      details: [
        service.baseAddress.toString(),
        '${service.name} · ${service.model}',
        context.tr('该服务将接收整条字幕的分批原文、行号、相邻原文、目标语言、模型和已配置的 API 密钥，用于翻译，可能收费。'),
        context.tr('授权仅适用于此服务，替换之前的授权。可在 AI 配置中撤销，撤销后停止后续发送，已发送的数据无法收回。'),
        if (service.baseAddress.scheme == 'http') context.tr(aiHttpWarning),
      ].join('\n\n'),
    );

Future<bool> _confirm(
  BuildContext context,
  String title, {
  String? details,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        scrollable: true,
        title: Text(c.tr(title)),
        content: details == null ? null : Text(details),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(c, false),
            child: Text(c.tr('取消')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(c.tr(details == null ? '确认' : '允许')),
          ),
        ],
      ),
    ) ??
    false;

class _ServiceEditor extends StatefulWidget {
  final AiService? service;
  const _ServiceEditor(this.service);
  @override
  State<_ServiceEditor> createState() => _ServiceEditorState();
}

class _ServiceEditorState extends State<_ServiceEditor> {
  late final name = TextEditingController(
    text: widget.service?.name ?? 'OpenAI',
  );
  late final url = TextEditingController(
    text: widget.service?.url ?? 'https://api.openai.com/v1',
  );
  late final secret = TextEditingController(text: widget.service?.key);
  late final model = TextEditingController(text: widget.service?.model);
  final scope = RequestScope();
  bool reveal = false, busy = false;
  List<String> models = [];
  String? message;
  @override
  void initState() {
    super.initState();
    var previous = url.text;
    url.addListener(() {
      if (url.text == previous) return;
      previous = url.text;
      secret.clear();
      setState(() => models = []);
    });
  }

  @override
  void dispose() {
    scope.cancel();
    for (final c in [name, url, secret, model]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> action(String operation) async {
    final service = AiService(
      name.text.trim(),
      aiAddress(url.text),
      secret.text.trim(),
      model.text.trim(),
    );
    final fetch = operation == 'models';
    if (service.name.isEmpty || (!fetch && service.model.isEmpty)) {
      setState(() => message = '请填写名称和模型');
      return;
    }
    try {
      service.endpoint('models');
    } on FormatException catch (e) {
      setState(() => message = e.message);
      return;
    }
    if (operation == 'save') {
      Navigator.pop(context, (service: service));
      return;
    }
    final trigger = FocusManager.instance.primaryFocus;
    try {
      Future<bool> approve(String prompt, List<Object> args) async {
        final allowed = await _confirm(
          context,
          fetch ? '获取模型列表' : '测试连接',
          details: context.tr(prompt, args),
        );
        if (!allowed || !mounted || ModalRoute.isCurrentOf(context) != true) {
          return false;
        }
        if (prompt != aiHttpWarning) {
          setState(() {
            busy = true;
            message = null;
          });
        }
        return true;
      }

      if (fetch) {
        final result = await service.models(scope, approve);
        if (mounted) {
          setState(() {
            models = result;
            if (model.text.isEmpty) model.text = result.first;
          });
        }
      } else {
        await service.testConnection(scope, approve);
        if (mounted) setState(() => message = '连接成功');
      }
    } on Cancelled {
      return;
    } catch (e) {
      if (mounted) {
        setState(
          () => message = e is ApiException
              ? 'HTTP ${e.status}'
              : '请求失败，请检查服务地址、密钥和模型',
        );
      }
    } finally {
      if (mounted && busy) {
        setState(() => busy = false);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              ModalRoute.isCurrentOf(context) == true &&
              trigger?.context != null &&
              trigger!.canRequestFocus) {
            trigger.requestFocus();
          }
        });
      }
    }
  }

  Widget field(
    String label,
    TextEditingController controller, {
    bool password = false,
  }) {
    final obscure = password && !reveal;
    final title = context.tr(label);
    final input = TextField(
      controller: controller,
      enabled: !busy,
      obscureText: obscure,
      enableSuggestions: !password,
      enableIMEPersonalizedLearning: false,
      autocorrect: false,
      decoration: InputDecoration(labelText: title),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: TvMode.of(context)
                ? TvKeyboardTarget(
                    label: title,
                    controller: controller,
                    enabled: !busy,
                    obscureText: obscure,
                    sensitive: password,
                    child: input,
                  )
                : input,
          ),
          if (password)
            IconButton(
              tooltip: context.tr('显示或隐藏密钥'),
              onPressed: () => setState(() => reveal = !reveal),
              icon: Icon(reveal ? Icons.visibility_off : Icons.visibility),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => SettingsRoutePage(
    title: context.tr('API 服务'),
    padding: const EdgeInsets.all(16),
    sliver: SliverToBoxAdapter(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsGroup(
            children: [
              ListTile(
                title: Text(context.tr('OpenAI 兼容接口')),
                subtitle: Text(context.tr('填写包含版本路径的基础地址。修改地址会清空密钥。')),
              ),
              field('名称', name),
              field('服务地址', url),
              if (url.text.trim().toLowerCase().startsWith('http:'))
                ListTile(
                  leading: const Icon(Icons.warning_amber),
                  title: Text(context.tr(aiHttpWarning)),
                ),
              field('API Key', secret, password: true),
              field('模型', model),
              if (models.isNotEmpty)
                GlassPicker<String>(
                  title: context.tr('选择模型'),
                  options: {for (final id in models) id: id},
                  value: model.text,
                  onChanged: (v) => setState(() => model.text = v),
                ),
              TextButton(
                autofocus: TvMode.of(context),
                onPressed: busy ? null : () => action('models'),
                child: Text(context.tr('获取模型列表')),
              ),
            ],
          ),
          if (busy) const LinearProgressIndicator(),
          if (message != null)
            Semantics(
              liveRegion: true,
              child: Text(context.tr(message!), textAlign: TextAlign.center),
            ),
          const SizedBox(height: 16),
          SettingsGroup(
            divided: true,
            children: [
              ListTile(
                title: Text(context.tr('测试连接')),
                subtitle: Text(context.tr('发送一条示例字幕，服务商可能收费。')),
                onTap: busy ? null : () => action('test'),
              ),
              ListTile(
                title: Text(context.tr('保存')),
                onTap: busy ? null : () => action('save'),
              ),
              if (widget.service != null)
                ListTile(
                  title: Text(
                    context.tr('删除'),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                  onTap: busy
                      ? null
                      : () async {
                          if (await _confirm(context, '删除服务') &&
                              context.mounted) {
                            Navigator.pop(context, (
                              service: null as AiService?,
                            ));
                          }
                        },
                ),
            ],
          ),
        ],
      ),
    ),
  );
}
