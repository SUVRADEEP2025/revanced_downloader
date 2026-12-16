import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:sentry/sentry.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:clarity_flutter/clarity_flutter.dart';
import 'package:rd_manager/models/models.dart';
import 'package:rd_manager/screens/all_apps_view.dart';
import 'package:rd_manager/screens/download_page.dart';
import 'package:rd_manager/screens/intro_screen.dart';
import 'package:rd_manager/screens/repo_data_list.dart';
import 'package:rd_manager/theme.dart';
import 'package:rd_manager/websocket.dart';
import 'package:rd_manager/notifications.dart';
import 'package:background_downloader/background_downloader.dart';
import 'dart:async';

const String kSentryDsn =
    'https://4908a3b922bbc235cadae7907b47deb7@o4510758181208064.ingest.de.sentry.io/4510758182781008';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  globalArgs = args;

  await FileDownloader().start(autoCleanDatabase: true);

  await Sentry.init((options) {
    options.dsn = kSentryDsn;
    options.tracesSampleRate = 1.0;
  }, appRunner: initApp);
}

List<String> globalArgs = <String>[];
void initApp() async {
  WebSocketService.init();

  final config = ClarityConfig(
    projectId: 'z1t1vwlt41',
    logLevel: LogLevel.None,
  );

  runApp(ClarityWidget(app: const MyApp(), clarityConfig: config));
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  @override
  void initState() {
    super.initState();
    _initializeNotifications();
  }

  Future<void> _initializeNotifications() async {
    await NotificationsService.init();
    await NotificationsService.register();
  }

  @override
  Widget build(BuildContext context) {
    final (:light, :dark) = resolveAppSchemes(null, null);

    return MaterialApp(
      title: 'ReVance Downloader',
      theme: buildAppTheme(light),
      darkTheme: buildAppTheme(dark),
      themeMode: ThemeMode.system,
      home: const MyHomePage(title: 'main page :)'),
    );
  }
}

class MyHomePage extends StatefulWidget {
  const MyHomePage({super.key, required this.title});

  final String title;

  @override
  State<MyHomePage> createState() => _MyHomePageState();
}

class _MyHomePageState extends State<MyHomePage> {
  Future<Widget> _checkPermissionsAndNavigate() async {
    final prefs = await SharedPreferences.getInstance();
    final bool introCompleted = prefs.getBool('intro_completed') ?? false;

    final bool notificationGranted = await Permission.notification.isGranted;
    final bool storageGranted =
        await Permission.manageExternalStorage.isGranted;
    final bool installGranted =
        await Permission.requestInstallPackages.isGranted;

    if (notificationGranted && storageGranted && installGranted) {
      if (introCompleted) {
        final repos = await loadRepoDataList();
        if (repos.isNotEmpty) {
          return RepoSelector(repos: repos);
        } else {
          // If intro is completed but no repos exist, show repo management
          return const RepoDataList();
        }
      } else {
        // Show intro if not completed
        return const IntroScreen();
      }
    }
    // If permissions not granted, show intro to get permissions
    return const IntroScreen();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Widget>(
      future: _checkPermissionsAndNavigate(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        } else if (snapshot.hasError) {
          return Scaffold(
            body: Center(child: Text('Error: ${snapshot.error}')),
          );
        } else {
          return snapshot.data!;
        }
      },
    );
  }
}

class RepoSelector extends StatefulWidget {
  const RepoSelector({super.key, required this.repos});

  final List<RepoData> repos;

  @override
  State<RepoSelector> createState() => _RepoSelectorState();
}

class _RepoSelectorState extends State<RepoSelector> {
  late int _selectedRepoIndex;

  @override
  void initState() {
    super.initState();
    // Default to "All Apps" (-1)
    _selectedRepoIndex = -1;
  }

  void _handleRepoChange(int index) {
    setState(() {
      _selectedRepoIndex = index;
    });
  }

  @override
  Widget build(BuildContext context) {
    // If index is -1, show All Apps
    if (_selectedRepoIndex == -1) {
      return AllAppsView(repos: widget.repos, onRepoChanged: _handleRepoChange);
    }

    // Otherwise show specific repo
    final selectedRepo = widget.repos[_selectedRepoIndex];

    return DownloadPage(
      key: ValueKey(selectedRepo.userName + selectedRepo.repoName),
      userName: selectedRepo.userName,
      repoName: selectedRepo.repoName,
      repos: widget.repos,
      currentIndex: _selectedRepoIndex,
      onRepoChanged: _handleRepoChange,
    );
  }
}
