import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import '../theme/apple_motion.dart';

enum BeaconMode { idle, live, http, bt, netdisk, media, done }

BeaconMode detectBeacon(String raw,
    {bool running = false,
    bool torrent = false,
    bool netdisk = false,
    bool media = false}) {
  final input = raw.trim().toLowerCase();
  final url = Uri.tryParse(input);
  if (netdisk) return BeaconMode.netdisk;
  if (torrent ||
      input.startsWith('magnet:') ||
      input.endsWith('.torrent') ||
      url?.path.endsWith('.torrent') == true) {
    return BeaconMode.bt;
  }
  if (media || input.contains('watch?v=') || input.contains('.m3u8')) {
    return BeaconMode.media;
  }
  if (url != null &&
      url.host.isNotEmpty &&
      const {'http', 'https'}.contains(url.scheme)) {
    return BeaconMode.http;
  }
  return running ? BeaconMode.live : BeaconMode.idle;
}

const _glyphs = {
  BeaconMode.live: [
    '....#....',
    '....#....',
    '....#....',
    '.#..#..#.',
    '..#.#.#..',
    '...###...',
    '....#....',
    '.........',
    '.#######.'
  ],
  BeaconMode.http: [
    '.....###.',
    '....#...#',
    '....#...#',
    '...###.#.',
    '..#.#.#..',
    '.#.###...',
    '#...#....',
    '#...#....',
    '.###.....'
  ],
  BeaconMode.bt: [
    '.##...##.',
    '.##...##.',
    '.##...##.',
    '.##...##.',
    '.##...##.',
    '.##...##.',
    '..##.##..',
    '...###...',
    '.........'
  ],
  BeaconMode.netdisk: [
    '.........',
    '...###...',
    '..#####..',
    '.#######.',
    '#########',
    '#########',
    '.#######.',
    '.........',
    '.........'
  ],
  BeaconMode.media: [
    '..#......',
    '..##.....',
    '..####...',
    '..#####..',
    '..######.',
    '..#####..',
    '..####...',
    '..##.....',
    '..#......'
  ],
  BeaconMode.done: [
    '.........',
    '.......#.',
    '......##.',
    '.....##..',
    '.#..##...',
    '.##.#....',
    '..###....',
    '...#.....',
    '.........'
  ],
};

class PixelBeacon extends StatefulWidget {
  final BeaconMode mode;
  final bool visible;
  final double speedFactor;
  const PixelBeacon(
      {super.key,
      required this.mode,
      this.visible = true,
      this.speedFactor = 1});
  @override
  State<PixelBeacon> createState() => _PixelBeaconState();
}

class _PixelBeaconState extends State<PixelBeacon>
    with SingleTickerProviderStateMixin {
  final cells = List<double>.filled(81, 0);
  final frame = ValueNotifier(0);
  late final Ticker ticker = createTicker(_tick);
  double time = 0;
  Duration previous = Duration.zero;
  bool reduced = false, initialized = false;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(PixelBeacon oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    reduced = AppleMotion.reduced(context);
    if (!initialized || reduced || !widget.visible) _update(1);
    initialized = true;
    if (reduced || !widget.visible || !TickerMode.valuesOf(context).enabled) {
      ticker.stop();
    } else if (!ticker.isActive) {
      previous = Duration.zero;
      ticker.start();
    }
  }

  void _tick(Duration elapsed) {
    final dt = math.min(.05, (elapsed - previous).inMicroseconds / 1e6);
    previous = elapsed;
    time += dt;
    _update(1 - math.exp(-14 * dt));
    frame.value++;
  }

  void _update(double decay) {
    final mode = widget.mode;
    final bitmap = _glyphs[mode == BeaconMode.idle ? BeaconMode.live : mode]!;
    final factor = widget.speedFactor.clamp(.5, 2);
    double wave(double a) => .5 + .5 * math.sin(a);
    for (int i = 0; i < 81; i++) {
      final r = i ~/ 9, c = i % 9;
      final double target = bitmap[r][c] != '#'
          ? 0.0
          : reduced
              ? 1.0
              : switch (mode) {
                  BeaconMode.done => 1.0,
                  BeaconMode.live => r == 8
                      ? .65 + .35 * math.sin(time * 4.5 * factor - 1.8)
                      : .42 + .58 * wave(time * 5.2 * factor - r * .72),
                  BeaconMode.idle =>
                    .48 + .42 * wave(time * 2.1 - (r + c) * .35),
                  BeaconMode.bt => math.min(
                      1.0,
                      .48 +
                          (r <= 1 ? .25 : 0) +
                          .45 * wave(time * 4.6 - r * .6)),
                  BeaconMode.media => .52 + .48 * wave(time * 4.8 - c * .75),
                  _ => .54 + .46 * wave(time * 4.2 - r * .45 - c * .55),
                };
      cells[i] += (target - cells[i]) * decay;
    }
  }

  @override
  void dispose() {
    ticker.dispose();
    frame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
      child: CustomPaint(
          size: const Size.square(26),
          painter: _BeaconPainter(cells, widget.mode,
              Theme.of(context).brightness == Brightness.dark, frame)));
}

class _BeaconPainter extends CustomPainter {
  final List<double> cells;
  final BeaconMode mode;
  final bool dark;
  _BeaconPainter(this.cells, this.mode, this.dark, Listenable frame)
      : super(repaint: frame);
  @override
  void paint(Canvas canvas, Size size) {
    final color = Color(switch (mode) {
      BeaconMode.netdisk || BeaconMode.done => dark ? 0xff2ed490 : 0xff128058,
      BeaconMode.media => dark ? 0xffc084fc : 0xff8a2be2,
      BeaconMode.bt => dark ? 0xff818cf8 : 0xff4f46e5,
      BeaconMode.idle => dark ? 0xffe2ecfa : 0xff2d3748,
      _ => dark ? 0xff40aeff : 0xff0076f5,
    });
    final base = dark ? .10 : .085;
    final paint = Paint();
    for (int i = 0; i < 81; i++) {
      final value = cells[i];
      paint.color = color.withValues(alpha: base + value * (1 - base) * .96);
      canvas.drawCircle(Offset(2 + i % 9 * 2.75, 2 + i ~/ 9 * 2.75),
          .88 + value * .16, paint);
    }
  }

  @override
  bool shouldRepaint(_BeaconPainter old) => true;
}
