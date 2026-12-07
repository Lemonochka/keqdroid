import 'package:flutter/widgets.dart';

class KequiLazyLoader extends StatefulWidget {
  const KequiLazyLoader({
    super.key,
    required this.active,
    required this.builder,
    this.placeholder = const SizedBox.shrink(),
    this.keepAlive = false,
  });

  final bool active;
  final WidgetBuilder builder;
  final Widget placeholder;
  final bool keepAlive;

  @override
  State<KequiLazyLoader> createState() => _KequiLazyLoaderState();
}

class _KequiLazyLoaderState extends State<KequiLazyLoader> {
  bool _activated = false;

  @override
  void initState() {
    super.initState();
    _activated = widget.active;
  }

  @override
  void didUpdateWidget(KequiLazyLoader old) {
    super.didUpdateWidget(old);
    if (widget.active) {
      _activated = true;
    } else if (!widget.keepAlive) {
      _activated = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.active && !(widget.keepAlive && _activated)) {
      return widget.placeholder;
    }
    final child = widget.builder(context);
    if (!widget.keepAlive) return child;
    return Offstage(
      offstage: !widget.active,
      child: TickerMode(
        enabled: widget.active,
        child: ExcludeFocus(
          excluding: !widget.active,
          child: ExcludeSemantics(excluding: !widget.active, child: child),
        ),
      ),
    );
  }
}
