import 'package:flutter/widgets.dart';

/// Cada grupo tiene su propio conjunto de vistas montadas. Las demás leen
/// datos actuales al abrirse, sin crear todas las pestañas en cada recarga.
class GroupRefreshController {
  final _listeners = <Future<void> Function()>{};

  Future<void> refresh() async {
    await Future.wait(_listeners.toList().map((reload) => reload()));
  }
}

class GroupRefreshScope extends InheritedWidget {
  const GroupRefreshScope({
    super.key,
    required this.controller,
    required super.child,
  });

  final GroupRefreshController controller;

  @override
  bool updateShouldNotify(GroupRefreshScope oldWidget) =>
      controller != oldWidget.controller;
}

/// Conserva el estado local (borradores, selección, scroll) durante la recarga.
mixin GroupRefresh<T extends StatefulWidget> on State<T> {
  GroupRefreshController? _groupRefresh;
  bool get hasGroupToolbar => _groupRefresh != null;

  Future<void> refreshGroup();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = context
        .dependOnInheritedWidgetOfExactType<GroupRefreshScope>()
        ?.controller;
    if (next == _groupRefresh) return;
    _groupRefresh?._listeners.remove(refreshGroup);
    _groupRefresh = next;
    next?._listeners.add(refreshGroup);
  }

  @override
  void dispose() {
    _groupRefresh?._listeners.remove(refreshGroup);
    super.dispose();
  }
}
