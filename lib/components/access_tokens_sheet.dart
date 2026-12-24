import 'package:easy_localization/easy_localization.dart';
import 'package:expressive_loading_indicator/expressive_loading_indicator.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/app_sources/codeberg.dart';
import 'package:obtainium/app_sources/gitcode.dart';
import 'package:obtainium/app_sources/gitee.dart';
import 'package:obtainium/app_sources/github.dart';
import 'package:obtainium/app_sources/gitlab.dart';
import 'package:obtainium/components/app_bottom_sheet.dart';
import 'package:obtainium/components/app_dropdown_field.dart';
import 'package:obtainium/components/ui_widgets.dart' show unfocusTextInput;
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/theme/app_form_field_styles.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher_string.dart';

enum AccessTokenProvider {
  github,
  gitlab,
  codeberg,
  codefloe,
  forgejoCustom,
  gitcode,
  gitee,
}

class SavedAccessTokenEntry {
  const SavedAccessTokenEntry({
    required this.provider,
    required this.label,
    required this.token,
    required this.validated,
    this.host,
  });

  final AccessTokenProvider provider;
  final String label;
  final String token;
  final bool validated;
  final String? host;
}

typedef AccessTokenValidator = Future<String?> Function(
  AccessTokenProvider provider,
  String token, {
  String? host,
});

const String _githubTokenHelpUrl =
    'https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens';
const String _githubTokenCreateUrl =
    'https://github.com/settings/personal-access-tokens';
const String _gitlabTokenHelpUrl =
    'https://docs.gitlab.com/user/profile/personal_access_tokens/#create-a-personal-access-token';
const String _gitlabTokenCreateUrl =
    'https://gitlab.com/-/user_settings/personal_access_tokens';
const String _codebergTokenCreateUrl =
    'https://codeberg.org/user/settings/applications';
const String _codefloeHost = 'codefloe.com';
const String _codefloeTokenCreateUrl =
    'https://codefloe.com/user/settings/applications';
const String _gitlabCredsKey = 'gitlab-creds';

String _providerDisplayName(AccessTokenProvider provider) {
  switch (provider) {
    case AccessTokenProvider.github:
      return 'GitHub';
    case AccessTokenProvider.gitlab:
      return 'GitLab';
    case AccessTokenProvider.codeberg:
      return 'Codeberg';
    case AccessTokenProvider.codefloe:
      return 'Codefloe';
    case AccessTokenProvider.forgejoCustom:
      return tr('accessTokensForgejoCustomHost');
    case AccessTokenProvider.gitcode:
      return 'GitCode';
    case AccessTokenProvider.gitee:
      return 'Gitee';
  }
}

/// Documentation URL explaining how to create a token for [provider].
String accessTokenHelpUrl(AccessTokenProvider provider) {
  switch (provider) {
    case AccessTokenProvider.github:
      return _githubTokenHelpUrl;
    case AccessTokenProvider.gitlab:
      return _gitlabTokenHelpUrl;
    case AccessTokenProvider.codeberg:
      return Codeberg.codebergTokenHelpUrl;
    case AccessTokenProvider.codefloe:
    case AccessTokenProvider.forgejoCustom:
      return Codeberg.tokenHelpUrl;
    case AccessTokenProvider.gitcode:
      return GitCode.tokenHelpUrl;
    case AccessTokenProvider.gitee:
      return Gitee.tokenHelpUrl;
  }
}

/// Direct URL to the token creation/settings page for [provider]. Returns null
/// for [AccessTokenProvider.forgejoCustom] until a valid [customHost] is given.
String? accessTokenCreateUrl(
  AccessTokenProvider provider, {
  String? customHost,
}) {
  switch (provider) {
    case AccessTokenProvider.github:
      return _githubTokenCreateUrl;
    case AccessTokenProvider.gitlab:
      return _gitlabTokenCreateUrl;
    case AccessTokenProvider.codeberg:
      return _codebergTokenCreateUrl;
    case AccessTokenProvider.codefloe:
      return _codefloeTokenCreateUrl;
    case AccessTokenProvider.forgejoCustom:
      final String? normalized = customHost != null
          ? Codeberg.normalizeTokenHost(customHost)
          : null;
      return normalized == null
          ? null
          : 'https://$normalized/user/settings/applications';
    case AccessTokenProvider.gitcode:
      return GitCode.tokenCreateUrl;
    case AccessTokenProvider.gitee:
      return Gitee.tokenCreateUrl;
  }
}

/// Returns all currently saved global access tokens across all supported
/// sources in a stable display order.
List<SavedAccessTokenEntry> loadSavedAccessTokens(
  SettingsProvider settingsProvider,
) {
  final List<SavedAccessTokenEntry> entries = <SavedAccessTokenEntry>[];

  final String githubPat =
      settingsProvider.getSettingString(GitHub.githubCredsKey)?.trim() ?? '';
  if (githubPat.isNotEmpty) {
    entries.add(
      SavedAccessTokenEntry(
        provider: AccessTokenProvider.github,
        label: 'GitHub',
        token: githubPat,
        validated: GitHub.hasValidatedPAT(githubPat, settingsProvider),
      ),
    );
  }

  final String gitlabPat =
      settingsProvider.getSettingString(_gitlabCredsKey)?.trim() ?? '';
  if (gitlabPat.isNotEmpty) {
    entries.add(
      SavedAccessTokenEntry(
        provider: AccessTokenProvider.gitlab,
        label: 'GitLab',
        token: gitlabPat,
        validated: GitLab.hasValidatedPAT(gitlabPat, settingsProvider),
      ),
    );
  }

  final Map<String, String> forgejoTokens = Codeberg.getGlobalHostTokens(
    settingsProvider,
  );
  final String? codebergToken = forgejoTokens[Codeberg.defaultHost];
  if (codebergToken != null && codebergToken.isNotEmpty) {
    entries.add(
      SavedAccessTokenEntry(
        provider: AccessTokenProvider.codeberg,
        label: 'Codeberg',
        host: Codeberg.defaultHost,
        token: codebergToken,
        validated: Codeberg.hasValidatedHostToken(
          Codeberg.defaultHost,
          codebergToken,
          settingsProvider,
        ),
      ),
    );
  }

  final String? codefloeToken = forgejoTokens[_codefloeHost];
  if (codefloeToken != null && codefloeToken.isNotEmpty) {
    entries.add(
      SavedAccessTokenEntry(
        provider: AccessTokenProvider.codefloe,
        label: 'Codefloe',
        host: _codefloeHost,
        token: codefloeToken,
        validated: Codeberg.hasValidatedHostToken(
          _codefloeHost,
          codefloeToken,
          settingsProvider,
        ),
      ),
    );
  }

  final List<String> customForgejoHosts =
      forgejoTokens.keys
          .where(
            (String host) =>
                host != Codeberg.defaultHost && host != _codefloeHost,
          )
          .toList()
        ..sort();
  for (final String host in customForgejoHosts) {
    final String token = forgejoTokens[host]!;
    entries.add(
      SavedAccessTokenEntry(
        provider: AccessTokenProvider.forgejoCustom,
        label: host,
        host: host,
        token: token,
        validated: Codeberg.hasValidatedHostToken(
          host,
          token,
          settingsProvider,
        ),
      ),
    );
  }

  final String gitcodeToken =
      settingsProvider.getSettingString(GitCode.tokenKey)?.trim() ?? '';
  if (gitcodeToken.isNotEmpty) {
    entries.add(
      SavedAccessTokenEntry(
        provider: AccessTokenProvider.gitcode,
        label: 'GitCode',
        token: gitcodeToken,
        validated: GitCode.hasValidatedToken(gitcodeToken, settingsProvider),
      ),
    );
  }

  final String giteeToken =
      settingsProvider.getSettingString(Gitee.tokenKey)?.trim() ?? '';
  if (giteeToken.isNotEmpty) {
    entries.add(
      SavedAccessTokenEntry(
        provider: AccessTokenProvider.gitee,
        label: 'Gitee',
        token: giteeToken,
        validated: Gitee.hasValidatedToken(giteeToken, settingsProvider),
      ),
    );
  }

  return entries;
}

Future<void> showAccessTokensSheet(
  BuildContext context, {
  AccessTokenValidator? validateToken,
}) {
  return showAppModalSheet<void>(
    context: context,
    builder: (BuildContext sheetContext) =>
        AccessTokensSheet(validateToken: validateToken),
  );
}

class AccessTokensSheet extends StatefulWidget {
  const AccessTokensSheet({super.key, this.validateToken});

  final AccessTokenValidator? validateToken;

  @override
  State<AccessTokensSheet> createState() => _AccessTokensSheetState();
}

class _AccessTokensSheetState extends State<AccessTokensSheet> {
  final TextEditingController _hostController = TextEditingController();
  final TextEditingController _tokenController = TextEditingController();

  AccessTokenProvider _selectedProvider = AccessTokenProvider.github;
  SavedAccessTokenEntry? _editingEntry;
  bool _checking = false;
  String? _errorMessage;
  String? _statusMessage;

  @override
  void dispose() {
    _hostController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  void _startEdit(SavedAccessTokenEntry entry) {
    setState(() {
      _editingEntry = entry;
      _selectedProvider = entry.provider;
      _hostController.text = entry.provider == AccessTokenProvider.forgejoCustom
          ? (entry.host ?? '')
          : '';
      _tokenController.text = entry.token;
      _errorMessage = null;
      _statusMessage = null;
    });
  }

  void _cancelEdit() {
    setState(() {
      _editingEntry = null;
      _hostController.clear();
      _tokenController.clear();
      _errorMessage = null;
      _statusMessage = null;
    });
  }

  void _removeEntry(
    SavedAccessTokenEntry entry,
    SettingsProvider settingsProvider,
  ) {
    switch (entry.provider) {
      case AccessTokenProvider.github:
        settingsProvider.setSettingString(GitHub.githubCredsKey, '');
        GitHub.clearPATValidation(settingsProvider);
      case AccessTokenProvider.gitlab:
        settingsProvider.setSettingString(_gitlabCredsKey, '');
        GitLab.clearPATValidation(settingsProvider);
      case AccessTokenProvider.codeberg:
        Codeberg.setGlobalHostToken(Codeberg.defaultHost, '', settingsProvider);
        Codeberg.clearHostTokenValidation(
          Codeberg.defaultHost,
          settingsProvider,
        );
      case AccessTokenProvider.codefloe:
        Codeberg.setGlobalHostToken(_codefloeHost, '', settingsProvider);
        Codeberg.clearHostTokenValidation(_codefloeHost, settingsProvider);
      case AccessTokenProvider.forgejoCustom:
        if (entry.host != null) {
          Codeberg.setGlobalHostToken(entry.host!, '', settingsProvider);
          Codeberg.clearHostTokenValidation(entry.host!, settingsProvider);
        }
      case AccessTokenProvider.gitcode:
        settingsProvider.setSettingString(GitCode.tokenKey, '');
        GitCode.clearTokenValidation(settingsProvider);
      case AccessTokenProvider.gitee:
        settingsProvider.setSettingString(Gitee.tokenKey, '');
        Gitee.clearTokenValidation(settingsProvider);
    }

    if (_editingEntry != null &&
        _editingEntry!.provider == entry.provider &&
        _editingEntry!.host == entry.host) {
      _cancelEdit();
    } else {
      setState(() {
        _errorMessage = null;
        _statusMessage = null;
      });
    }
  }

  Future<String?> _runValidation(
    AccessTokenProvider provider,
    String token, {
    String? host,
  }) {
    final AccessTokenValidator? override = widget.validateToken;
    if (override != null) {
      return override(provider, token, host: host);
    }
    switch (provider) {
      case AccessTokenProvider.github:
        return GitHub.validatePAT(token);
      case AccessTokenProvider.gitlab:
        return GitLab.validatePAT(token);
      case AccessTokenProvider.codeberg:
        return Codeberg.validateToken(token, host: Codeberg.defaultHost);
      case AccessTokenProvider.codefloe:
        return Codeberg.validateToken(token, host: _codefloeHost);
      case AccessTokenProvider.forgejoCustom:
        return Codeberg.validateToken(token, host: host ?? '');
      case AccessTokenProvider.gitcode:
        return GitCode.validateToken(token);
      case AccessTokenProvider.gitee:
        return Gitee.validateToken(token);
    }
  }

  String _validatedMessage(AccessTokenProvider provider) {
    switch (provider) {
      case AccessTokenProvider.github:
        return tr('githubPATValidated');
      case AccessTokenProvider.gitlab:
        return tr('gitlabPATValidated');
      case AccessTokenProvider.codeberg:
        return tr('codebergTokenValidated');
      case AccessTokenProvider.codefloe:
      case AccessTokenProvider.forgejoCustom:
        return tr('forgejoTokenValidated');
      case AccessTokenProvider.gitcode:
        return tr('gitcodeTokenValidated');
      case AccessTokenProvider.gitee:
        return tr('giteeTokenValidated');
    }
  }

  Future<void> _saveCurrent(SettingsProvider settingsProvider) async {
    unfocusTextInput();
    final AccessTokenProvider provider = _selectedProvider;
    String? resolvedHost;
    if (provider == AccessTokenProvider.forgejoCustom) {
      resolvedHost = Codeberg.normalizeTokenHost(
        _editingEntry?.host ?? _hostController.text,
      );
      if (resolvedHost == null) {
        setState(() {
          _errorMessage = tr('forgejoInvalidHost');
          _statusMessage = null;
        });
        return;
      }
    }

    final String trimmedToken = _tokenController.text.trim();
    if (trimmedToken.isEmpty) {
      if (_editingEntry != null) {
        _removeEntry(_editingEntry!, settingsProvider);
      }
      return;
    }

    setState(() {
      _checking = true;
      _errorMessage = null;
      _statusMessage = null;
    });

    final String? error = await _runValidation(
      provider,
      trimmedToken,
      host: resolvedHost,
    );

    if (!mounted) return;
    if (error != null) {
      setState(() {
        _checking = false;
        _errorMessage = error;
      });
      return;
    }

    switch (provider) {
      case AccessTokenProvider.github:
        settingsProvider.setSettingString(GitHub.githubCredsKey, trimmedToken);
        GitHub.storePATValidation(trimmedToken, settingsProvider);
      case AccessTokenProvider.gitlab:
        settingsProvider.setSettingString(_gitlabCredsKey, trimmedToken);
        GitLab.storePATValidation(trimmedToken, settingsProvider);
      case AccessTokenProvider.codeberg:
        Codeberg.setGlobalHostToken(
          Codeberg.defaultHost,
          trimmedToken,
          settingsProvider,
        );
        Codeberg.storeHostTokenValidation(
          Codeberg.defaultHost,
          trimmedToken,
          settingsProvider,
        );
      case AccessTokenProvider.codefloe:
        Codeberg.setGlobalHostToken(
          _codefloeHost,
          trimmedToken,
          settingsProvider,
        );
        Codeberg.storeHostTokenValidation(
          _codefloeHost,
          trimmedToken,
          settingsProvider,
        );
      case AccessTokenProvider.forgejoCustom:
        Codeberg.setGlobalHostToken(
          resolvedHost!,
          trimmedToken,
          settingsProvider,
        );
        Codeberg.storeHostTokenValidation(
          resolvedHost,
          trimmedToken,
          settingsProvider,
        );
      case AccessTokenProvider.gitcode:
        settingsProvider.setSettingString(GitCode.tokenKey, trimmedToken);
        GitCode.storeTokenValidation(trimmedToken, settingsProvider);
      case AccessTokenProvider.gitee:
        settingsProvider.setSettingString(Gitee.tokenKey, trimmedToken);
        Gitee.storeTokenValidation(trimmedToken, settingsProvider);
    }

    setState(() {
      _checking = false;
      _editingEntry = null;
      _hostController.clear();
      _tokenController.clear();
      _errorMessage = null;
      _statusMessage = _validatedMessage(provider);
    });
  }

  @override
  Widget build(BuildContext context) {
    final SettingsProvider settingsProvider = context.watch<SettingsProvider>();
    final ThemeData theme = Theme.of(context);
    final ColorScheme colorScheme = theme.colorScheme;
    final List<SavedAccessTokenEntry> savedEntries = loadSavedAccessTokens(
      settingsProvider,
    );
    final bool needsCustomHost =
        _selectedProvider == AccessTokenProvider.forgejoCustom;
    final bool canSubmit =
        !_checking &&
        _tokenController.text.trim().isNotEmpty &&
        (!needsCustomHost ||
            (_editingEntry?.host ?? _hostController.text).trim().isNotEmpty);

    return AppSheetScaffold(
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(tr('accessTokens'), style: theme.textTheme.titleLarge),
          const SizedBox(height: 4),
          Text(
            tr('accessTokensDescription'),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
      bodyPadding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
      bodyChildren: <Widget>[
        if (_editingEntry != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    tr(
                      'accessTokensEditingLabel',
                      args: <String>[_editingEntry!.label],
                    ),
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: colorScheme.primary,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: _checking ? null : _cancelEdit,
                  child: Text(tr('cancel')),
                ),
              ],
            ),
          ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            Expanded(
              child: appDropdownField<AccessTokenProvider>(
                key: ValueKey<AccessTokenProvider>(_selectedProvider),
                context: context,
                value: _selectedProvider,
                enabled: !_checking && _editingEntry == null,
                labelText: tr('accessTokensSourceLabel'),
                items: AccessTokenProvider.values
                    .map(
                      (AccessTokenProvider provider) =>
                          DropdownMenuItem<AccessTokenProvider>(
                            value: provider,
                            child: Text(_providerDisplayName(provider)),
                          ),
                    )
                    .toList(),
                onChanged: (AccessTokenProvider? next) {
                  if (next == null) return;
                  setState(() {
                    _selectedProvider = next;
                    if (next != AccessTokenProvider.forgejoCustom) {
                      _hostController.clear();
                    }
                    _errorMessage = null;
                    _statusMessage = null;
                  });
                },
              ),
            ),
            const SizedBox(width: 4),
            IconButton(
              icon: const Icon(Icons.help_outline_rounded),
              tooltip: tr('accessTokensHelpTooltip'),
              onPressed: () {
                launchUrlString(
                  accessTokenHelpUrl(_selectedProvider),
                  mode: LaunchMode.externalApplication,
                );
              },
            ),
            Builder(
              builder: (BuildContext buttonContext) {
                final String? createUrl = accessTokenCreateUrl(
                  _selectedProvider,
                  customHost: _editingEntry?.host ?? _hostController.text,
                );
                return IconButton(
                  icon: const Icon(Icons.open_in_new_rounded),
                  tooltip: tr('accessTokensOpenTokenPageTooltip'),
                  onPressed: createUrl == null
                      ? null
                      : () {
                          launchUrlString(
                            createUrl,
                            mode: LaunchMode.externalApplication,
                          );
                        },
                );
              },
            ),
          ],
        ),
        if (needsCustomHost) ...<Widget>[
          const SizedBox(height: 12),
          TextField(
            controller: _hostController,
            enabled: !_checking && _editingEntry == null,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: appPageOutlinedInputDecoration(
              context,
              labelText: tr('forgejoInstanceHostLabel'),
              hintText: tr('forgejoInstanceHostHint'),
              isDense: true,
            ),
            onChanged: (_) {
              setState(() {
                _errorMessage = null;
                _statusMessage = null;
              });
            },
          ),
        ],
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            Expanded(
              child: TextField(
                controller: _tokenController,
                enabled: !_checking,
                obscureText: true,
                autocorrect: false,
                decoration: appPageOutlinedInputDecoration(
                  context,
                  labelText: tr('accessTokensTokenLabel'),
                  isDense: true,
                ),
                onChanged: (_) {
                  setState(() {
                    _errorMessage = null;
                    _statusMessage = null;
                  });
                },
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 48,
              height: 56,
              child: Center(
                child: _checking
                    ? SizedBox(
                        width: 20,
                        height: 20,
                        child: ExpressiveLoadingIndicator(
                          color: colorScheme.primary,
                          constraints: const BoxConstraints.tightFor(
                            width: 20,
                            height: 20,
                          ),
                        ),
                      )
                    : IconButton.filledTonal(
                        icon: const Icon(Icons.save_rounded),
                        tooltip: tr('save'),
                        onPressed: canSubmit
                            ? () => _saveCurrent(settingsProvider)
                            : null,
                      ),
              ),
            ),
          ],
        ),
        if (_errorMessage != null) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            _errorMessage!,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.error,
            ),
          ),
        ] else if (_statusMessage != null) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            _statusMessage!,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.primary,
            ),
          ),
        ],
        const SizedBox(height: 20),
        Text(
          tr('accessTokensSavedSection'),
          style: theme.textTheme.titleSmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        if (savedEntries.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              tr('accessTokensNoTokensConfigured'),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          )
        else
          Card(
            margin: EdgeInsets.zero,
            elevation: 0,
            color: colorScheme.surfaceContainerHigh,
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: <Widget>[
                for (
                  int index = 0;
                  index < savedEntries.length;
                  index++
                ) ...<Widget>[
                  if (index > 0)
                    Divider(
                      height: 1,
                      indent: 16,
                      endIndent: 16,
                      color: colorScheme.outlineVariant,
                    ),
                  Builder(
                    builder: (BuildContext itemContext) {
                      final SavedAccessTokenEntry entry = savedEntries[index];
                      final String statusText = tr(
                        entry.validated
                            ? 'forgejoTokenStatusValidated'
                            : 'forgejoTokenStatusSaved',
                      );
                      final String subtitle =
                          entry.provider == AccessTokenProvider.forgejoCustom
                          ? 'Forgejo · $statusText'
                          : statusText;
                      return ListTile(
                        leading: Icon(
                          entry.validated
                              ? Icons.verified_user_rounded
                              : Icons.key_rounded,
                          color: entry.validated
                              ? colorScheme.primary
                              : colorScheme.onSurfaceVariant,
                        ),
                        title: Text(entry.label),
                        subtitle: Text(subtitle),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            IconButton(
                              icon: const Icon(Icons.edit_rounded),
                              tooltip: tr('edit'),
                              onPressed: _checking
                                  ? null
                                  : () => _startEdit(entry),
                            ),
                            IconButton(
                              icon: const Icon(Icons.delete_outline_rounded),
                              tooltip: tr('remove'),
                              onPressed: _checking
                                  ? null
                                  : () => _removeEntry(entry, settingsProvider),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}
