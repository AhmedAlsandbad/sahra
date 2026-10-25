import 'package:flutter/widgets.dart';

/// Space reserved at the top of each page for the floating top navigation bar.
class TopInset extends InheritedWidget {
  final double value;
  const TopInset({super.key, required this.value, required super.child});

  static double of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TopInset>()?.value ?? 0;

  @override
  bool updateShouldNotify(TopInset old) => old.value != value;
}

const kTopNavHeight = 72.0;
