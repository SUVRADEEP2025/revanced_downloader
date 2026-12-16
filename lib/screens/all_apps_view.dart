import 'dart:developer';

import 'package:material_ui/material_ui.dart';

import 'package:rd_manager/download_coordinator.dart';
import 'package:rd_manager/models/models.dart';
import 'package:rd_manager/screens/repo_data_list.dart';
import 'package:rd_manager/services/asset_status_service.dart';
import 'package:rd_manager/services/github_api.dart';
import 'package:rd_manager/widgets/widgets.dart';

class AllAppsEntry {
  final GithubAsset asset;
  final RepoData repo;

  const AllAppsEntry({required this.asset, required this.repo});
}

class AllAppsView extends StatefulWidget {
  final List<RepoData> repos;
  final Function(int) onRepoChanged;

  const AllAppsView({
    super.key,
    required this.repos,
    required this.onRepoChanged,
  });

  @override
  State<AllAppsView> createState() => _AllAppsViewState();
}

class _AllAppsViewState extends State<AllAppsView> {
  final GithubApi _api = GithubApi();
  final DownloadCoordinator _downloadCoordinator = DownloadCoordinator();

  bool _isLoading = true;
  List<AllAppsEntry> _entries = [];
  Map<String, AssetState> _statuses = {};
  String? _errorMessage;
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    _fetchAllReleases();
  }

  @override
  void dispose() {
    _downloadCoordinator.dispose();
    _api.close();
    super.dispose();
  }

  Future<void> _fetchAllReleases() async {
    try {
      setState(() {
        _isLoading = true;
        _errorMessage = null;
        _entries = [];
      });

      final List<AllAppsEntry> entries = [];

      // Fetch from all repositories in parallel.
      final results = await Future.wait(
        widget.repos.map((repo) async {
          try {
            final assets = await _api.fetchLatestAssets(
              repo.userName,
              repo.repoName,
              archFilter: false,
            );
            return MapEntry(repo, assets);
          } catch (e) {
            log('Error fetching from ${repo.userName}/${repo.repoName}: $e');
            return MapEntry<RepoData, List<GithubAsset>>(repo, []);
          }
        }),
      );
      for (final entry in results) {
        for (final asset in entry.value) {
          entries.add(AllAppsEntry(asset: asset, repo: entry.key));
        }
      }

      if (!mounted) return;
      setState(() {
        _entries = entries;
        _isLoading = false;
        if (_entries.isEmpty) {
          _errorMessage =
              'No assets found. Please check your internet or repository list.';
        }
      });

      // Fetch metadata and statuses for All Apps in parallel.
      await Future.wait([
        _api.fillMissingIcons(entries.map((e) => e.asset).toList()),
        _refreshStatuses(),
      ]);
      if (mounted) setState(() {});
    } catch (e) {
      log(e.toString());
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = 'An unexpected error occurred.';
      });
    }
  }

  Future<void> _refreshStatuses() async {
    await AssetStatusService.instance.refresh();
    final statuses = await AssetStatusService.instance.resolveAll(
      _entries.map((e) => e.asset),
    );
    if (!mounted) return;
    setState(() => _statuses = statuses);
  }

  List<AllAppsEntry> get _filteredEntries {
    if (_searchQuery.isEmpty) return _entries;
    final q = _searchQuery.toLowerCase();
    return _entries
        .where((entry) => entry.asset.name.toLowerCase().contains(q))
        .toList();
  }

  void _showActionOptions(AllAppsEntry entry) {
    if (!mounted) return;
    showAssetActionSheet(
      context,
      asset: entry.asset,
      repo: entry.repo,
      onDownload: (_) => _processDownload(entry),
    );
  }

  Future<void> _processDownload(AllAppsEntry entry) async {
    final asset = entry.asset;
    if (!mounted) return;

    // Show the dialog before starting the download so that any
    // synchronous error callbacks can safely dismiss it.
    final dialogFuture = showDownloadProgressDialog(
      context,
      coordinator: _downloadCoordinator,
      assetName: asset.name,
      onCancel: () {
        _downloadCoordinator.cancelDownload();
        _snack('Download cancelled');
      },
    );

    try {
      await _downloadCoordinator.startDownload(
        DownloadRequest(
          name: asset.name,
          url: asset.downloadUrl,
          digest: asset.digest,
        ),
        onCompleted: () {
          if (!mounted) return;
          if (Navigator.canPop(context)) Navigator.pop(context);
          _snack('Installation started');
          // Mark the asset as downloaded right away.
          AssetStatusService.instance.invalidateDownloads();
          _refreshStatuses();
        },
        onError: (message) {
          if (!mounted) return;
          if (Navigator.canPop(context)) Navigator.pop(context);
          _snack(message);
        },
      );
    } catch (e, st) {
      log('Failed to start download: $e', stackTrace: st);
      if (!mounted) return;
      if (Navigator.canPop(context)) Navigator.pop(context);
      _snack('Failed to start download');
    }

    // Ensure the dialog has completed (i.e. been popped) before finishing.
    await dialogFuture;
  }

  void _openManageRepos() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => const RepoDataList()),
    ).then((_) {
      // Refresh when returning from settings.
      _fetchAllReleases();
    });
  }

  void _snack(String msg) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('All Apps'),
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert),
            onSelected: (value) {
              if (value == 'manage') _openManageRepos();
            },
            itemBuilder: (context) => [
              const PopupMenuItem<String>(
                value: 'manage',
                child: Row(
                  children: [
                    Icon(Icons.settings),
                    SizedBox(width: 12),
                    Text('Manage Repositories'),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
      drawer: RepoDrawer(
        repos: widget.repos,
        selectedIndex: -1,
        onSelectRepo: widget.onRepoChanged,
        onSelectAllApps: () {
          // Already on All Apps.
        },
        onManageRepos: _openManageRepos,
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_isLoading) return const Center(child: CircularProgressIndicator());

    if (_errorMessage != null || _entries.isEmpty) {
      final hasError = _errorMessage != null;
      return RefreshIndicator(
        onRefresh: _fetchAllReleases,
        child: LayoutBuilder(
          builder: (context, constraints) {
            return SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              child: SizedBox(
                height: constraints.maxHeight,
                child: EmptyState(
                  icon: hasError ? Icons.error_outline : Icons.inbox_outlined,
                  title: hasError ? 'Could not load apps' : 'No apps found',
                  message:
                      _errorMessage ??
                      'No apps found across all repositories. Pull down to refresh.',
                  action: FilledButton.tonalIcon(
                    onPressed: _fetchAllReleases,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Retry'),
                  ),
                ),
              ),
            );
          },
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _fetchAllReleases,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: AppSearchBar(
              hintText: 'Search assets...',
              onChanged: (value) => setState(() => _searchQuery = value),
            ),
          ),
          Expanded(
            child: _filteredEntries.isEmpty
                ? EmptyState(
                    icon: Icons.search_off,
                    title: 'No apps match "$_searchQuery"',
                    message: 'Try a different search term.',
                  )
                : ListView.builder(
                    physics: const AlwaysScrollableScrollPhysics(),
                    itemCount: _filteredEntries.length,
                    itemBuilder: (context, index) {
                      final entry = _filteredEntries[index];
                      final state = _statuses['${entry.asset.id}'];
                      return AssetListItem(
                        asset: entry.asset,
                        repo: entry.repo,
                        onTap: () => _showActionOptions(entry),
                        onLongPress: () =>
                            shareAssetLink(context, entry.asset.downloadUrl),
                        status: switch (state) {
                          AssetState.downloaded => AssetStatus.downloaded,
                          AssetState.updatable => AssetStatus.updatable,
                          AssetState.upToDate => AssetStatus.upToDate,
                          _ => AssetStatus.none,
                        },
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
