import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kequi/kequi.dart';

void main() {
  testWidgets('loadKequiShader and static shader loaders resolve in standalone package', (
    tester,
  ) async {
    final program = await loadKequiShader('shaders/smooth_fade.frag');
    expect(program, isNotNull);

    await SmoothFade.load();
    await FloatingBar.load();
    await LiquidWave.loadShaders();
    await LiquidBud.load();
  });

  testWidgets('KequiBottomNav supports dynamic destinations and tap selection', (
    tester,
  ) async {
    var tapped = -1;
    final destinations = const [
      KequiNavDestination(icon: Icons.home_rounded, label: 'Home'),
      KequiNavDestination(
        icon: Icons.explore_rounded,
        label: 'Explore',
        badge: true,
      ),
      KequiNavDestination(icon: Icons.favorite_rounded, label: 'Saved'),
      KequiNavDestination(icon: Icons.settings_rounded, label: 'Settings'),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: const SizedBox.expand(),
          bottomNavigationBar: KequiBottomNav(
            index: 0,
            destinations: destinations,
            onTap: (i) => tapped = i,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Home'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.favorite_rounded));
    await tester.pumpAndSettle();
    expect(tapped, 2);
  });

  testWidgets('KequiLiquidBottomNav handles 4 destinations safely', (
    tester,
  ) async {
    var selected = 0;
    final destinations = const [
      KequiNavDestination(icon: Icons.dns_rounded, label: 'A'),
      KequiNavDestination(icon: Icons.public_rounded, label: 'B'),
      KequiNavDestination(icon: Icons.tune_rounded, label: 'C'),
      KequiNavDestination(icon: Icons.info_rounded, label: 'D'),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: const SizedBox.expand(),
          bottomNavigationBar: KequiLiquidBottomNav(
            index: selected,
            destinations: destinations,
            style: LiquidBarStyle.mainland,
            onTap: (i) => selected = i,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('A'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.info_rounded));
    await tester.pumpAndSettle();
    expect(selected, 3);
  });

  testWidgets('KequiNavRail, ExpressivePage, ExpressiveGroup, LiquidToastHost, SmoothScroll, ShapeLoadingIndicator mount standalone', (
    tester,
  ) async {
    var railTapped = -1;
    await tester.pumpWidget(
      MaterialApp(
        home: LiquidToastHost(
          child: Row(
            children: [
              KequiNavRail(
                index: 0,
                destinations: const [
                  KequiNavDestination(icon: Icons.star_rounded, label: 'One'),
                  KequiNavDestination(icon: Icons.bolt_rounded, label: 'Two'),
                ],
                onTap: (i) => railTapped = i,
              ),
              Expanded(
                child: SmoothScroll(
                  builder: (_, _) => ExpressivePage(
                    title: 'Demo',
                    largeTitle: false,
                    children: [
                      ExpressiveGroup(
                        children: [
                          ExpressiveActionTile(
                            icon: Icons.tune_rounded,
                            title: 'Action',
                            onTap: () {},
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      const Center(child: ShapeLoadingIndicator()),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Demo'), findsOneWidget);
    expect(find.text('Action'), findsOneWidget);
    expect(find.byType(ShapeLoadingIndicator), findsOneWidget);

    await tester.tap(find.text('Two'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(railTapped, 1);

    LiquidToast.show(const LiquidToast(message: Text('Hello kequi')));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('Hello kequi'), findsOneWidget);

    LiquidToast.hide();
    await tester.pump(const Duration(milliseconds: 700));
  });
}
