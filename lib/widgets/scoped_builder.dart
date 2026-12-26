import 'package:flutter/widgets.dart';

/// Rebuilds only when an immutable selected value or explicit configuration changes.
/// The cached child also survives unrelated rebuilds of this widget's parent.
class ScopedBuilder<T> extends StatefulWidget {
  final Listenable source;
  final T Function() select;
  final Widget Function(BuildContext, T) builder;
  final Object? configuration;
  const ScopedBuilder(
      {super.key,
      required this.source,
      required this.select,
      required this.builder,
      this.configuration});
  @override
  State<ScopedBuilder<T>> createState() => _ScopedBuilderState<T>();
}

class _ScopedBuilderState<T> extends State<ScopedBuilder<T>> {
  late T _value;
  Widget? _child;
  @override
  void initState() {
    super.initState();
    _value = widget.select();
    widget.source.addListener(_changed);
  }

  void _changed() {
    final next = widget.select();
    if (next != _value) {
      setState(() {
        _value = next;
        _child = null;
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _child = null;
  }

  @override
  void didUpdateWidget(covariant ScopedBuilder<T> old) {
    super.didUpdateWidget(old);
    if (!identical(old.source, widget.source)) {
      old.source.removeListener(_changed);
      widget.source.addListener(_changed);
    }
    final next = widget.select();
    if (next != _value || old.configuration != widget.configuration) {
      _value = next;
      _child = null;
    }
  }

  @override
  void dispose() {
    widget.source.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _child ??= widget.builder(context, _value);
}
