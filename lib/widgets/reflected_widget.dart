import 'package:material_ui/material_ui.dart';

class ReflectedWidget extends StatelessWidget {
  final Widget child;
  final double reflectionRatio;
  final double shadowHeight;
  final double opacity;
  final double scale;

  const ReflectedWidget({
    super.key,
    required this.child,
    this.reflectionRatio = 0.3,
    this.shadowHeight = 20.0,
    this.opacity = 0.5,
    this.scale = 1.0,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        child,
        SizedBox(height: shadowHeight),
        ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (bounds) => LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.white.withValues(alpha: opacity),
              Colors.transparent,
            ],
          ).createShader(bounds),
          child: ClipRect(
            child: Align(
              alignment: Alignment.topCenter,
              heightFactor: reflectionRatio,
              child: Transform.scale(
                scale: scale,
                alignment: Alignment.topCenter,
                child: Transform.scale(
                  scaleY: reflectionRatio,
                  alignment: Alignment.topCenter,
                  child: Transform(
                    alignment: Alignment.center,
                    transform: Matrix4.identity()
                      ..scaleByDouble(1.0, -1.0, 1.0, 1.0),
                    child: child,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
