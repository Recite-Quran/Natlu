import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Shown until there is something to read. The launch screens of Android, iOS
/// and the website draw the same picture before Flutter runs, so a change of
/// size, place or color here belongs there too.
class SplashScreen extends StatelessWidget {
  /// What went wrong, when the app cannot open.
  final String? error;

  const SplashScreen({super.key, this.error});

  static const List<Color> _sky = [
    Color(0xFF0D2129),
    Color(0xFF123640),
    Color(0xFF2C6470),
  ];
  static const Color _light = Color(0xFFF6F0E3);

  static const Widget title = Text.rich(
    TextSpan(
      text: 'القرآن\n',
      children: [
        TextSpan(
          text: 'العظيم',
          style: TextStyle(color: Color(0xFF8CC3D1)),
        ),
      ],
    ),
    textDirection: TextDirection.rtl,
    textAlign: TextAlign.center,
    textScaler: TextScaler.noScaling,
    style: TextStyle(
      fontFamily: 'vazirmatn',
      fontWeight: FontWeight.w800,
      fontSize: 54, // Android shows no launch art outside a circle of 192.
      height: 1.18,
      color: _light,
    ),
  );

  static const Widget ayah = SizedBox(
    width: 200,
    height: 80,
    child: Center(
      child: Text(
        'وما أسألكم عليه من أجر\nإن أجري إلا على رب العالمين',
        textDirection: TextDirection.rtl,
        textAlign: TextAlign.center,
        textScaler: TextScaler.noScaling,
        style: TextStyle(
          fontFamily: 'vazirmatn',
          fontWeight: FontWeight.w400,
          fontSize: 17,
          height: 1.9,
          color: Color(0xFFCFE0E3),
        ),
      ),
    ),
  );

  /// The middle of the title, higher up where a phone on its side is short.
  static double _middle(double height) => math.min(height / 2, height - 230);

  @override
  Widget build(BuildContext context) => Material(
    child: DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: _sky,
        ),
      ),
      child: Stack(
        alignment: Alignment.bottomCenter,
        children: [
          Positioned(
            top: _middle(MediaQuery.sizeOf(context).height) - 144,
            height: 288,
            child: const Center(child: title),
          ),
          const Positioned(bottom: 60, child: ayah),
          Positioned(
            left: 32,
            right: 32,
            bottom: 156,
            child: Center(
              child: error == null
                  ? SizedBox(
                      width: 44,
                      child: LinearProgressIndicator(
                        minHeight: 3,
                        color: _light,
                        backgroundColor: _light.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    )
                  : Text(
                      error!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: _light, fontSize: 14),
                    ),
            ),
          ),
        ],
      ),
    ),
  );
}
