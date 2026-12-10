import 'package:flutter/foundation.dart';

import '../data/models.dart';

enum Destination { home, schemas, data, snaps, remote, activity, keys }

/// Where the app is. Each route knows its rail destination.
sealed class AppRoute {
  const AppRoute();
  Destination get destination;
}

/// What needs attention, what to continue, and recent changes.
class HomeRoute extends AppRoute {
  const HomeRoute({this.justEnabled = false});

  /// Shows the "Confdb enabled" confirmation once, right after enabling.
  final bool justEnabled;
  @override
  Destination get destination => Destination.home;
}

/// Every schema: acknowledged, drafts and the Snap Store's.
class SchemasRoute extends AppRoute {
  const SchemasRoute({this.filter = SchemaFilter.all});
  final SchemaFilter filter;
  @override
  Destination get destination => Destination.schemas;
}

/// The Schemas page's quick filters.
enum SchemaFilter { all, drafts, problems, outOfSync }

class OnboardingRoute extends AppRoute {
  const OnboardingRoute({this.choose = false});
  final bool choose;
  @override
  Destination get destination => choose ? Destination.schemas : Destination.home;
}

/// A schema being authored: the editor, then its playground step.
sealed class AuthoringRoute extends AppRoute {
  const AuthoringRoute();
  SchemaId get id;
  String? get view;

  @override
  Destination get destination => Destination.schemas;
}

class SchemaEditorRoute extends AuthoringRoute {
  const SchemaEditorRoute(this.id, {this.view, this.focusStoragePath});
  @override
  final SchemaId id;
  @override
  final String? view;
  final String? focusStoragePath;
}

/// The editor's preview step: a read-only look at the full confdb-schema
/// assertion (views and storage schema) before picking a signing key.
class PreviewRoute extends AuthoringRoute {
  const PreviewRoute(this.id, {required this.view});
  @override
  final SchemaId id;
  @override
  final String view;
}

/// The editor's signing-key step: pick (or create) the key to sign with,
/// before the sign dialog itself.
class SigningKeyRoute extends AuthoringRoute {
  const SigningKeyRoute(this.id, {required this.view});
  @override
  final SchemaId id;
  @override
  final String view;
}

/// The editor's playground step, reached after signing and acknowledging, to
/// try the newly-applied revision.
class PlaygroundRoute extends AuthoringRoute {
  const PlaygroundRoute(this.id, {required this.view, this.path, this.snap});
  @override
  final SchemaId id;
  @override
  final String view;
  final String? path;
  final String? snap;
}

class DataRoute extends AppRoute {
  const DataRoute({this.view, this.key, this.query});
  final ViewRef? view;
  final String? key;

  final String? query;

  @override
  Destination get destination => Destination.data;
}

/// Snaps with confdb plugs: their connections, and why one can't reach a
/// value.
class SnapsRoute extends AppRoute {
  const SnapsRoute({this.snap, this.whyPath, this.pivot = SnapsPivot.bySnap});
  final String? snap;

  /// Opens the diagnosis for [snap] reading this storage path.
  final String? whyPath;
  final SnapsPivot pivot;
  @override
  Destination get destination => Destination.snaps;
}

/// How the Snaps page groups connections.
enum SnapsPivot { bySnap, byView, map }

/// Confdb on other devices, through the Store's message service.
class RemoteRoute extends AppRoute {
  const RemoteRoute({this.device, this.compose = false});

  /// Device ID whose activity is shown first.
  final String? device;

  /// Opens New message on arrival.
  final bool compose;
  @override
  Destination get destination => Destination.remote;
}

/// snapd's confdb changes, newest first.
class ActivityRoute extends AppRoute {
  const ActivityRoute({this.change});

  /// A change to show expanded.
  final int? change;
  @override
  Destination get destination => Destination.activity;
}

/// The signing keys in the host keyring and their Snap Store registration.
class KeysRoute extends AppRoute {
  const KeysRoute();
  @override
  Destination get destination => Destination.keys;
}

class AppController extends ChangeNotifier {
  AppController({AppRoute initial = const HomeRoute(), this.remoteEnabled = true})
    : _route = initial is RemoteRoute && !remoteEnabled ? const HomeRoute() : initial;

  /// Whether the Remote page and everything that leads to it is shown; off
  /// with `CONFDB_REMOTE=false`.
  final bool remoteEnabled;

  AppRoute _route;
  String? _account;
  SystemStatus? _status;

  AppRoute get route => _route;

  /// Developer account ("confdb" until known).
  String get account => _account ?? 'confdb';

  /// Whether the backend reported the developer account.
  bool get accountKnown => _account != null;
  SystemStatus? get status => _status;

  void go(AppRoute route) {
    _route = route is RemoteRoute && !remoteEnabled ? const HomeRoute() : route;
    notifyListeners();
  }

  /// Refines the current route (selected key, resolved default view). Same as
  /// [go]; named separately so screens read clearly.
  void replace(AppRoute route) {
    _route = route;
    notifyListeners();
  }

  void goTo(Destination d) => go(switch (d) {
    Destination.home => const HomeRoute(),
    Destination.schemas => const SchemasRoute(),
    Destination.data => const DataRoute(),
    Destination.snaps => const SnapsRoute(),
    Destination.remote => const RemoteRoute(),
    Destination.activity => const ActivityRoute(),
    Destination.keys => const KeysRoute(),
  });

  /// Schema editor pane widths, kept for the session.
  static const defaultViewsPaneWidth = 260.0;
  static const defaultTreePaneWidth = 340.0;
  static const defaultJsonPaneWidth = 500.0;
  double viewsPaneWidth = defaultViewsPaneWidth;
  double treePaneWidth = defaultTreePaneWidth;
  double jsonPaneWidth = defaultJsonPaneWidth;

  bool _statusError = false;

  /// snapd didn't answer the last status check.
  bool get statusError => _statusError;

  void setStatus(SystemStatus status) {
    _status = status;
    _statusError = false;
    notifyListeners();
  }

  void setStatusError() {
    _statusError = true;
    notifyListeners();
  }

  void setAccount(String account) {
    _account = account;
    notifyListeners();
  }
}
