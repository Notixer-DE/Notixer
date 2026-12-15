import 'dart:io';
import 'package:dart_pdf_editor_assets/dart_pdf_editor_assets.dart';
import 'package:dart_pdf_editor/dart_pdf_editor.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'data/notebook.dart';
import 'data/display_preferences.dart';
import 'data/library_backup.dart';
import 'data/file_gateway.dart';
import 'ui/document_workspace.dart';
import 'input/stylus_eraser.dart';
import 'ui/noter_theme.dart';

void main() {
  NoterBinding();
  registerBundledEditorAssets();
  LicenseRegistry.addLicense(() async* {
    final copyright = await rootBundle.loadString('COPYRIGHT');
    final gpl = await rootBundle.loadString('LICENSE');
    yield LicenseEntryWithLineBreaks(['Notixer'], '$copyright\n$gpl');
    for (final family in ['Inter', 'Manrope']) {
      yield LicenseEntryWithLineBreaks([
        family,
      ], await rootBundle.loadString('assets/fonts/v2/$family.txt'));
    }
    final roboto = await rootBundle.loadString(
      'assets/fonts/roboto/Roboto_LICENSE.txt',
    );
    yield LicenseEntryWithLineBreaks(['Roboto'], roboto);
  });
  FileGateway.initialize();
  runApp(const NoterApp());
}

class NoterApp extends StatefulWidget {
  const NoterApp({super.key, this.repository, this.navigatorKey, this.builder});
  final LocalNotebookRepository? repository;
  final GlobalKey<NavigatorState>? navigatorKey;
  final TransitionBuilder? builder;
  @override
  State<NoterApp> createState() => _NoterAppState();
}

class _NoterAppState extends State<NoterApp> {
  ThemeMode _appearance = ThemeMode.system;
  DisplayPreferences? _display;
  Object? _style;
  void _updateStyle() {
    final d = _display!;
    final style = (
      d.number('accent'),
      d.flag('amoled', false),
      d.density,
      d.zoom('interfaceZoom'),
    );
    if (mounted && style != _style) setState(() => _style = style);
  }

  void _attach(DisplayPreferences d) {
    _display?.removeListener(_updateStyle);
    _display = d..addListener(_updateStyle);
    _updateStyle();
  }

  @override
  void dispose() {
    _display?.removeListener(_updateStyle);
    super.dispose();
  }

  void _appearanceChanged(ThemeMode value) {
    if (mounted && _appearance != value) setState(() => _appearance = value);
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Notixer',
    navigatorKey: widget.navigatorKey,
    debugShowCheckedModeBanner: false,
    locale: const Locale('en'),
    supportedLocales: const [Locale('en')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
      DartPdfEditorLocalizations.delegate,
    ],
    theme: NoterTheme.personalized(Brightness.light, _display),
    darkTheme: NoterTheme.personalized(Brightness.dark, _display),
    themeMode: _appearance,
    builder: (context, child) {
      final themed = Builder(
        builder: (context) {
          final media = MediaQuery.of(context);
          final scale = _display?.zoom('interfaceZoom') ?? 1.0;
          return MediaQuery(
            data: scale == 1
                ? media
                : media.copyWith(
                    textScaler: TextScaler.linear(
                      media.textScaler.scale(16) / 16 * scale,
                    ),
                  ),
            child: Theme(
              data: _display?.density == null
                  ? NoterTheme.forWindow(context)
                  : Theme.of(context),
              child: child ?? const SizedBox.shrink(),
            ),
          );
        },
      );
      return widget.builder?.call(context, themed) ?? themed;
    },
    home: _Startup(
      onDisplay: _attach,
      repository: widget.repository,
      onAppearanceChanged: _appearanceChanged,
    ),
  );
}

class _Startup extends StatefulWidget {
  final ValueChanged<DisplayPreferences> onDisplay;
  const _Startup({
    required this.onDisplay,
    this.repository,
    required this.onAppearanceChanged,
  });
  final LocalNotebookRepository? repository;
  final ValueChanged<ThemeMode> onAppearanceChanged;
  @override
  State<_Startup> createState() => _StartupState();
}

class _StartupState extends State<_Startup> {
  late Future<LocalNotebookRepository> _repository;
  LocalNotebookRepository? _opened;
  AutomaticBackupScheduler? _backups;
  Future<bool> Function()? _previousFallback;
  late final Future<bool> Function() _fallbackHandler = _flushBeforeClose;
  Future<bool> _flushBeforeClose() async {
    await _opened?.flush();
    return true;
  }

  @override
  void initState() {
    super.initState();
    _previousFallback = FileGateway.fallbackBeforeClose;
    _repository = _open();
  }

  Future<LocalNotebookRepository> _open() async {
    final repository =
        widget.repository ??
        LocalNotebookRepository(
          Directory(
            p.join((await getApplicationSupportDirectory()).path, 'notebooks'),
          ),
        );
    await repository.directory.create(recursive: true);
    final display = repository.catalog.displayPreferences;
    await display.load();
    if (mounted) {
      widget.onDisplay(display);
      widget.onAppearanceChanged(ThemeMode.values.byName(display.appearance));
      _opened = repository;
      _backups = AutomaticBackupScheduler(
        repository,
        isForeground: () =>
            WidgetsBinding.instance.lifecycleState == null ||
            WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
      )..start();
      FileGateway.fallbackBeforeClose = _fallbackHandler;
    }
    return repository;
  }

  @override
  void dispose() {
    _backups?.dispose();
    if (identical(FileGateway.fallbackBeforeClose, _fallbackHandler)) {
      FileGateway.fallbackBeforeClose = _previousFallback;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _repository,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      }
      if (snapshot.hasError) {
        return Scaffold(
          body: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SelectableText('Could not open storage: ${snapshot.error}'),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: () {
                      final opening = _open();
                      setState(() {
                        _repository = opening;
                      });
                    },
                    child: const Text('Try again'),
                  ),
                ],
              ),
            ),
          ),
        );
      }
      return DocumentWorkspace(
        repository: snapshot.data!,
        onAppearanceChanged: widget.onAppearanceChanged,
      );
    },
  );
}
