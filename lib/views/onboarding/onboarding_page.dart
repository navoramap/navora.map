import 'package:flutter/material.dart';

class OnboardingPage extends StatefulWidget {
  final Future<void> Function() onComplete;

  const OnboardingPage({super.key, required this.onComplete});

  @override
  State<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends State<OnboardingPage> {
  static const _accent = Color(0xFFFF6B00);
  static const _slides = [
    _OnboardingSlide(
      eyebrow: 'ŞEHRİNİ KEŞFET',
      title: 'Yakınında neler var?',
      description: 'Çevrendeki mekânları haritada gör, ilgini çeken yerleri kolayca keşfet.',
      icon: Icons.explore_rounded,
    ),
    _OnboardingSlide(
      eyebrow: 'KOLAYCA YOLUNU BUL',
      title: 'Ara ve yola çık',
      description: 'Bir yer ara, sana uygun rotayı seç ve yolculuğunu harita üzerinden takip et.',
      icon: Icons.alt_route_rounded,
    ),
    _OnboardingSlide(
      eyebrow: 'BİRLİKTE DAHA GÜZEL',
      title: 'Yakınındakilerle buluş',
      description: 'Genel sohbete katıl, sohbet odalarını keşfet ve çevrendeki topluluğa bağlan.',
      icon: Icons.forum_rounded,
    ),
    _OnboardingSlide(
      eyebrow: 'TOPLULUĞUNU KEŞFET',
      title: 'Paylaş ve haberdar ol',
      description: 'Keşfet alanında topluluk mekânlarını ve emlak, kayıp hayvan, sahiplendirme ilanlarını incele.',
      icon: Icons.diversity_3_rounded,
    ),
  ];

  final PageController _pageController = PageController();
  int _currentPage = 0;
  bool _isCompleting = false;

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _finish() async {
    if (_isCompleting) return;
    setState(() => _isCompleting = true);
    try {
      await widget.onComplete();
    } catch (error) {
      if (!mounted) return;
      setState(() => _isCompleting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Tanıtım kapatılamadı. Tekrar deneyin.')),
      );
      rethrow;
    }
  }

  void _next() {
    if (_currentPage == _slides.length - 1) {
      _finish();
      return;
    }
    _pageController.nextPage(
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Scaffold(
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF21170F), Color(0xFF121212), Color(0xFF121212)],
            stops: [0, 0.4, 1],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 10, 22, 4),
                child: Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: _accent.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.explore_rounded,
                        color: Color(0xFFFF9A3D),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      'NAVORA',
                      style: theme.textTheme.titleMedium?.copyWith(
                        letterSpacing: 2,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: _isCompleting ? null : _finish,
                      child: Text(
                        'Atla',
                        style: TextStyle(color: colors.onSurfaceVariant),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: PageView.builder(
                  controller: _pageController,
                  itemCount: _slides.length,
                  onPageChanged: (index) =>
                      setState(() => _currentPage = index),
                  itemBuilder: (context, index) {
                    final page = _slides[index];
                    return SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(22, 12, 22, 12),
                      child: Column(
                        children: [
                          _FeaturePreview(index: index, icon: page.icon),
                          const SizedBox(height: 26),
                          Text(
                            page.eyebrow,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Color(0xFFFF9A3D),
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 1.8,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            page.title,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.headlineSmall?.copyWith(
                              fontSize: 26,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 10),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 340),
                            child: Text(
                              page.description,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: colors.onSurfaceVariant,
                                height: 1.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 6, 22, 20),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: List.generate(_slides.length, (index) {
                        final selected = index == _currentPage;
                        return AnimatedContainer(
                          duration: const Duration(milliseconds: 200),
                          margin: const EdgeInsets.symmetric(horizontal: 4),
                          width: selected ? 24 : 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: selected ? _accent : const Color(0xFF535353),
                            borderRadius: BorderRadius.circular(8),
                          ),
                        );
                      }),
                    ),
                    const SizedBox(height: 18),
                    SizedBox(
                      width: double.infinity,
                      height: 54,
                      child: FilledButton(
                        onPressed: _isCompleting ? null : _next,
                        style: FilledButton.styleFrom(
                          backgroundColor: _accent,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        child: _isCompleting
                            ? const SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Text(
                                    _currentPage == _slides.length - 1
                                        ? 'Navora’ya başla'
                                        : 'Devam et',
                                    style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  const Icon(Icons.arrow_forward_rounded),
                                ],
                              ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '${_currentPage + 1} / ${_slides.length}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OnboardingSlide {
  final String eyebrow;
  final String title;
  final String description;
  final IconData icon;

  const _OnboardingSlide({
    required this.eyebrow,
    required this.title,
    required this.description,
    required this.icon,
  });
}

class _FeaturePreview extends StatelessWidget {
  final int index;
  final IconData icon;

  const _FeaturePreview({required this.index, required this.icon});

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: 1.18,
      child: Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: const Color(0xFF1B1B1B),
          borderRadius: BorderRadius.circular(26),
          border: Border.all(color: const Color(0xFF49372A)),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFFFF6B00).withValues(alpha: 0.12),
              blurRadius: 35,
              spreadRadius: 1,
            ),
          ],
        ),
        child: Stack(
          children: [
            Positioned.fill(child: _previewBody(index)),
            Positioned(
              top: 14,
              right: 14,
              child: Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: const Color(0xE6202020),
                  borderRadius: BorderRadius.circular(13),
                  border: Border.all(color: const Color(0xFF48413A)),
                ),
                child: Icon(icon, size: 20, color: const Color(0xFFFF9A3D)),
              ),
            ),
            Positioned(
              left: 18,
              top: 17,
              child: Row(
                children: [
                  const Icon(Icons.circle, color: Color(0xFFFF6B00), size: 9),
                  const SizedBox(width: 7),
                  Text(
                    'NAVORA MAP',
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: Colors.white70,
                      letterSpacing: 1.3,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _previewBody(int page) {
    switch (page) {
      case 0:
        return const _MapPreview();
      case 1:
        return const _RoutePreview();
      case 2:
        return const _ChatPreview();
      default:
        return const _ExplorePreview();
    }
  }
}

class _MapPreview extends StatelessWidget {
  const _MapPreview();

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(
          child: CustomPaint(
            painter: _MapRoadPainter(color: const Color(0xFF394344)),
          ),
        ),
        const Positioned(
          left: 25,
          top: 75,
          child: _MapPlacePin(icon: Icons.local_cafe_rounded, label: 'Kahve'),
        ),
        const Positioned(
          right: 33,
          top: 116,
          child: _MapPlacePin(
            icon: Icons.park_rounded,
            label: 'Park',
            color: Color(0xFF4CAF83),
          ),
        ),
        Positioned(
          left: 18,
          right: 18,
          bottom: 17,
          child: _PreviewSearchBar(
            icon: Icons.search_rounded,
            text: 'Yakınında bir yer ara',
          ),
        ),
      ],
    );
  }
}

class _RoutePreview extends StatelessWidget {
  const _RoutePreview();

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(
          child: CustomPaint(
            painter: _MapRoadPainter(
              color: const Color(0xFF394344),
              showRoute: true,
            ),
          ),
        ),
        Positioned(
          left: 18,
          right: 18,
          bottom: 16,
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xF2222222),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: const Color(0xFF48413A)),
            ),
            child: const Row(
              children: [
                Icon(Icons.alt_route_rounded, color: Color(0xFFFF9A3D)),
                SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'En uygun rota',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      SizedBox(height: 3),
                      Text(
                        '12 dk  ·  3,4 km',
                        style: TextStyle(color: Colors.white60, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.navigation_rounded, color: Color(0xFFFF6B00)),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ChatPreview extends StatelessWidget {
  const _ChatPreview();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(17, 66, 17, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _ChatBubble(
            text: 'Merhaba! Yakınlarda güzel bir kahveci var mı?',
            isMine: false,
          ),
          const SizedBox(height: 10),
          const _ChatBubble(
            text: 'Parkın yanındaki yeri deneyebilirsin ☕',
            isMine: true,
          ),
          const SizedBox(height: 10),
          const _ChatBubble(
            text: 'Teşekkürler, hemen bakıyorum!',
            isMine: false,
          ),
          const Spacer(),
          Container(
            height: 39,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: const Color(0xFF292929),
              borderRadius: BorderRadius.circular(13),
              border: Border.all(color: const Color(0xFF45413D)),
            ),
            child: const Row(
              children: [
                Expanded(
                  child: Text(
                    'Mesajını yaz...',
                    style: TextStyle(color: Colors.white38, fontSize: 12),
                  ),
                ),
                Icon(Icons.send_rounded, color: Color(0xFFFF9A3D), size: 17),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ExplorePreview extends StatelessWidget {
  const _ExplorePreview();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(17, 65, 17, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Çevrende keşfet',
            style: TextStyle(
              color: Colors.white,
              fontSize: 17,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 12),
          const Wrap(
            spacing: 7,
            children: [
              _PreviewChip(icon: Icons.home_work_rounded, label: 'Emlak'),
              _PreviewChip(icon: Icons.pets_rounded, label: 'Hayvanlar'),
              _PreviewChip(icon: Icons.place_rounded, label: 'Mekânlar'),
            ],
          ),
          const SizedBox(height: 12),
          const Expanded(
            child: Row(
              children: [
                Expanded(
                  child: _ListingCard(
                    icon: Icons.home_rounded,
                    title: 'Yeni ilanlar',
                    subtitle: 'Yakınındaki fırsatlar',
                    color: Color(0xFF4D7865),
                  ),
                ),
                SizedBox(width: 9),
                Expanded(
                  child: _ListingCard(
                    icon: Icons.pets_rounded,
                    title: 'Dostunu bul',
                    subtitle: 'Kayıp ve sahiplendirme',
                    color: Color(0xFF765F4D),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MapPlacePin extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;

  const _MapPlacePin({
    required this.icon,
    required this.label,
    this.color = const Color(0xFFFF6B00),
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Container(
          width: 35,
          height: 35,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 2),
            boxShadow: const [
              BoxShadow(
                color: Colors.black54,
                blurRadius: 8,
                offset: Offset(0, 3),
              ),
            ],
          ),
          child: Icon(icon, size: 17, color: Colors.white),
        ),
        const SizedBox(height: 4),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: const Color(0xD91B1B1B),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 10,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }
}

class _PreviewSearchBar extends StatelessWidget {
  final IconData icon;
  final String text;

  const _PreviewSearchBar({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 46,
      padding: const EdgeInsets.symmetric(horizontal: 13),
      decoration: BoxDecoration(
        color: const Color(0xF2222222),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: const Color(0xFF48413A)),
      ),
      child: Row(
        children: [
          Icon(icon, color: const Color(0xFFFF9A3D), size: 20),
          const SizedBox(width: 9),
          Text(
            text,
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
          const Spacer(),
          const Icon(Icons.tune_rounded, color: Colors.white54, size: 18),
        ],
      ),
    );
  }
}

class _ChatBubble extends StatelessWidget {
  final String text;
  final bool isMine;

  const _ChatBubble({required this.text, required this.isMine});

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: isMine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 245),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: isMine ? const Color(0xFF713B1D) : const Color(0xFF292929),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Text(
          text,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 12,
            height: 1.3,
          ),
        ),
      ),
    );
  }
}

class _PreviewChip extends StatelessWidget {
  final IconData icon;
  final String label;

  const _PreviewChip({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF2A211B),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFF533D2D)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: const Color(0xFFFF9A3D)),
          const SizedBox(width: 4),
          Text(
            label,
            style: const TextStyle(color: Colors.white70, fontSize: 10),
          ),
        ],
      ),
    );
  }
}

class _ListingCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final Color color;

  const _ListingCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.22),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: color.withValues(alpha: 0.65)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: color.withValues(alpha: 0.95), size: 23),
          const SizedBox(height: 8),
          Text(
            title,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white60, fontSize: 10),
          ),
        ],
      ),
    );
  }
}

class _MapRoadPainter extends CustomPainter {
  final Color color;
  final bool showRoute;

  const _MapRoadPainter({required this.color, this.showRoute = false});

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFF20292A),
    );

    final roadPaint = Paint()
      ..color = color
      ..strokeWidth = 12
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    final minorRoadPaint = Paint()
      ..color = color.withValues(alpha: 0.55)
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    final roads = [
      Path()
        ..moveTo(size.width * 0.08, size.height * 0.42)
        ..cubicTo(
          size.width * 0.30,
          size.height * 0.34,
          size.width * 0.58,
          size.height * 0.48,
          size.width * 1.08,
          size.height * 0.28,
        ),
      Path()
        ..moveTo(size.width * 0.28, size.height * 0.22)
        ..cubicTo(
          size.width * 0.46,
          size.height * 0.39,
          size.width * 0.39,
          size.height * 0.66,
          size.width * 0.68,
          size.height * 1.08,
        ),
      Path()
        ..moveTo(size.width * 0.02, size.height * 0.72)
        ..cubicTo(
          size.width * 0.31,
          size.height * 0.57,
          size.width * 0.62,
          size.height * 0.82,
          size.width * 1.06,
          size.height * 0.59,
        ),
      Path()
        ..moveTo(size.width * 0.78, size.height * 0.05)
        ..cubicTo(
          size.width * 0.68,
          size.height * 0.32,
          size.width * 0.85,
          size.height * 0.58,
          size.width * 0.77,
          size.height * 0.96,
        ),
    ];
    for (final road in roads) {
      canvas.drawPath(road, roadPaint);
    }

    final crossRoad = Path()
      ..moveTo(size.width * 0.02, size.height * 0.55)
      ..cubicTo(
        size.width * 0.34,
        size.height * 0.45,
        size.width * 0.65,
        size.height * 0.64,
        size.width * 1.04,
        size.height * 0.43,
      );
    canvas.drawPath(crossRoad, minorRoadPaint);

    if (showRoute) {
      final route = Path()
        ..moveTo(size.width * 0.18, size.height * 0.79)
        ..cubicTo(
          size.width * 0.31,
          size.height * 0.63,
          size.width * 0.48,
          size.height * 0.72,
          size.width * 0.57,
          size.height * 0.48,
        )
        ..cubicTo(
          size.width * 0.65,
          size.height * 0.29,
          size.width * 0.79,
          size.height * 0.4,
          size.width * 0.88,
          size.height * 0.22,
        );
      canvas.drawPath(
        route,
        Paint()
          ..color = const Color(0xFFFF6B00)
          ..strokeWidth = 6
          ..strokeCap = StrokeCap.round
          ..style = PaintingStyle.stroke,
      );
      for (final point in [
        Offset(size.width * 0.18, size.height * 0.79),
        Offset(size.width * 0.88, size.height * 0.22),
      ]) {
        canvas.drawCircle(point, 8, Paint()..color = Colors.white);
        canvas.drawCircle(point, 5, Paint()..color = const Color(0xFFFF6B00));
      }
    }
  }

  @override
  bool shouldRepaint(covariant _MapRoadPainter oldDelegate) =>
      color != oldDelegate.color || showRoute != oldDelegate.showRoute;
}
