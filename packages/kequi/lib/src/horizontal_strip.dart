import 'package:flutter/widgets.dart';

import 'horizontal_mouse_scroll.dart';

class KequiHorizontalStrip extends StatefulWidget {
  const KequiHorizontalStrip({
    super.key,
    required this.height,
    required this.itemCount,
    required this.itemBuilder,
    this.spacing = 12,
    this.padding = EdgeInsets.zero,
    this.physics,
  });

  final double height;
  final int itemCount;
  final NullableIndexedWidgetBuilder itemBuilder;
  final double spacing;
  final EdgeInsetsGeometry padding;
  final ScrollPhysics? physics;

  @override
  State<KequiHorizontalStrip> createState() => _KequiHorizontalStripState();
}

class _KequiHorizontalStripState extends State<KequiHorizontalStrip> {
  final ScrollController _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: widget.height,
      child: HorizontalMouseScroll(
        controller: _controller,
        child: ListView.separated(
          controller: _controller,
          scrollDirection: Axis.horizontal,
          padding: widget.padding,
          physics: widget.physics,
          itemCount: widget.itemCount,
          separatorBuilder: (_, _) => SizedBox(width: widget.spacing),
          itemBuilder: widget.itemBuilder,
        ),
      ),
    );
  }
}
