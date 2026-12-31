part of '../terminal_shell.dart';

class _Header extends StatelessWidget {
  const _Header({
    required this.now,
    required this.weekStart,
    required this.banner,
    required this.collapsed,
    required this.glitch,
    this.active = true,
    this.clock24 = true,
    this.clock = DateTime.now,
    this.homeCalendar = false,
    this.onHomeCalendarChanged,
    this.instantCollapse = false,
    this.flights,
    this.onClock,
    this.onCalendar,
    this.onSettings,
    this.onNewTab,
    this.onWorkbook,
    this.calendarDots,
  });
  final _FlightRegistry? flights;
  final VoidCallback? onClock;
  final VoidCallback? onCalendar;
  final _CalendarDots? calendarDots;

  /// The gear (edit mode) and terminal (new tab) buttons right of the banner.
  final VoidCallback? onSettings;
  final VoidCallback? onNewTab;

  /// Opens Workbook; null while it isn't installed.
  final VoidCallback? onWorkbook;
  final bool clock24;
  final DateTime Function() clock;
  final bool homeCalendar;
  final ValueChanged<bool>? onHomeCalendarChanged;
  final DateTime now;
  final WeekStart weekStart;
  final String banner;
  final bool collapsed;
  final bool glitch;
  final bool active;
  final bool instantCollapse;
  @override
  Widget build(BuildContext context) {
    final date =
        '${_weekday(now.weekday)} ${now.day.toString().padLeft(2, '0')} ${_month(now.month)}';
    final content = KeyedSubtree(
      key: ValueKey(collapsed ? 'header-collapsed' : 'header-expanded'),
      child: _content(context, date),
    );
    // Under "remove animations" switch directly: AnimatedSize with a zero
    // duration asserts (it re-dirties itself during layout).
    if (!context.uiAnimate || instantCollapse) {
      return UnconstrainedBox(
        constrainedAxis: Axis.horizontal,
        alignment: Alignment.topCenter,
        clipBehavior: Clip.hardEdge,
        child: content,
      );
    }
    final duration = context.ui.motionSlow * 1.5;
    // The header folds into one line as the keyboard opens and unfolds as it
    // closes: size and fade together, slowly, so the glass panes never jump.
    return ClipRect(
      child: AnimatedSize(
        duration: duration,
        curve: Curves.easeInOutCubic,
        alignment: Alignment.topCenter,
        child: UnconstrainedBox(
          constrainedAxis: Axis.horizontal,
          alignment: Alignment.topCenter,
          clipBehavior: Clip.hardEdge,
          child: AnimatedSwitcher(
            duration: duration,
            switchInCurve: Curves.easeOut,
            switchOutCurve: Curves.easeIn,
            // The keyboard can fold and unfold the header several times
            // inside one animation; each key is kept once (see the helper).
            layoutBuilder: uniqueKeySwitcherLayout(
              alignment: Alignment.topCenter,
            ),
            child: content,
          ),
        ),
      ),
    );
  }

  Widget _content(BuildContext context, String date) {
    if (collapsed) {
      return SizedBox(
        height: 28,
        child: Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: context.ui.space2),
            child: Text(
              '$banner  $date  ${clockText(now, clock24)}',
              style: context.uiText.code.copyWith(color: context.ui.text),
            ),
          ),
        ),
      );
    }
    return _HomeWidgets(
      now: now,
      weekStart: weekStart,
      banner: banner,
      glitch: glitch,
      active: active,
      clock24: clock24,
      clock: clock,
      homeCalendar: homeCalendar,
      onHomeCalendarChanged: onHomeCalendarChanged,
      flights: flights,
      onClock: onClock,
      onCalendar: onCalendar,
      onSettings: onSettings,
      onNewTab: onNewTab,
      onWorkbook: onWorkbook,
      calendarDots: calendarDots,
      dateLine: (
        weekday: _weekday(now.weekday),
        date: '${now.day} ${_month(now.month)} ${now.year}',
      ),
    );
  }

  static String _month(int m) => const [
    '',
    'jan',
    'feb',
    'mar',
    'apr',
    'may',
    'jun',
    'jul',
    'aug',
    'sep',
    'oct',
    'nov',
    'dec',
  ][m];
  static String _weekday(int d) =>
      const ['', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'][d];
}

class _Calendar extends StatelessWidget {
  const _Calendar({
    required this.now,
    required this.weekStart,
    this.events = const {},
  });
  final DateTime now;
  final WeekStart weekStart;

  /// Days of this month with calendar events: a dot under each.
  final Set<int> events;
  @override
  Widget build(BuildContext c) {
    final first = DateTime(now.year, now.month, 1);
    final start = switch (weekStart) {
      WeekStart.monday => 1,
      WeekStart.saturday => 6,
      WeekStart.sunday => 7,
    };
    final offset = (first.weekday - start + 7) % 7;
    final cells = List.generate(42, (i) {
      final day = i - offset + 1;
      return day > 0 && day <= DateTime(now.year, now.month + 1, 0).day
          ? day
          : null;
    });
    final names = <String>['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];
    final ordered = [...names.skip(start - 1), ...names.take(start - 1)];
    return Column(
      children: [
        Row(
          children: [
            for (final name in ordered)
              Expanded(
                child: Center(child: Text(name[0], style: c.uiText.caption)),
              ),
          ],
        ),
        Expanded(
          child: Column(
            children: [
              for (var week = 0; week < 6; week++)
                Expanded(
                  child: Row(
                    children: [
                      for (var day = 0; day < 7; day++)
                        Expanded(
                          child: _CalendarCell(
                            day: cells[week * 7 + day],
                            today: now.day,
                            event: events.contains(cells[week * 7 + day]),
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _CalendarCell extends StatelessWidget {
  const _CalendarCell({
    required this.day,
    required this.today,
    this.event = false,
  });
  final int? day;
  final int today;
  final bool event;
  @override
  Widget build(BuildContext c) {
    final label = _label(c);
    if (!event) return Center(child: label);
    // The dot hangs just under the number, so event days keep the same
    // baseline as the rest of the row.
    return Center(
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          label,
          Positioned(
            bottom: -_dot,
            child: SizedBox.square(
              key: ValueKey('calendar-dot-$day'),
              dimension: _dot,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: c.ui.primary,
                  shape: BoxShape.circle,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  static const _dot = 3.5;

  Widget _label(BuildContext c) => day == today
      ? DecoratedBox(
          decoration: BoxDecoration(color: c.ui.primary),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: c.ui.space1,
              vertical: c.ui.space1 / 2,
            ),
            child: Text(
              '$day',
              style: c.uiText.caption.copyWith(color: c.ui.primaryContrast),
            ),
          ),
        )
      : Text(day?.toString() ?? '', style: c.uiText.caption);
}

/// Days with calendar events, per month, for the home calendar's dots.
/// [request] asks the platform once per month (the calendar page calls it when
/// it is shown); after [markStale] the next request asks again, keeping the
/// old dots until the answer comes. Nothing is asked while not [foreground].
class _CalendarDots extends ChangeNotifier {
  _CalendarDots(this._load);
  final Future<List<int>> Function(int year, int month) _load;
  final _days = <int, Set<int>>{};
  final _loading = <int>{};
  final _stale = <int>{};
  bool _disposed = false;

  /// The launcher is in front (set from the app lifecycle).
  bool foreground = true;

  static int _key(int year, int month) => year * 12 + month - 1;

  Set<int> daysOf(int year, int month) => _days[_key(year, month)] ?? const {};

  void request(int year, int month) {
    final key = _key(year, month);
    if (!foreground || _loading.contains(key)) return;
    if (_days.containsKey(key) && !_stale.contains(key)) return;
    _loading.add(key);
    _load(year, month).then(
      (days) => _store(key, days.toSet()),
      onError: (Object _) => _store(key, _days[key] ?? const <int>{}),
    );
  }

  void _store(int key, Set<int> days) {
    _loading.remove(key);
    _stale.remove(key);
    if (_disposed) return;
    final old = _days[key];
    _days[key] = days;
    if (old == null ? days.isNotEmpty : !setEquals(old, days))
      notifyListeners();
  }

  void markStale() => _stale.addAll(_days.keys);

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// "14:05" with the 24-hour clock, "2:05 pm" with `clock 12h`; with
/// [seconds], "14:05:09" / "2:05:09 pm".
String clockText(DateTime t, bool clock24, {bool seconds = false}) {
  final mm = t.minute.toString().padLeft(2, '0');
  final ss = seconds ? ':${t.second.toString().padLeft(2, '0')}' : '';
  if (clock24) return '${t.hour.toString().padLeft(2, '0')}:$mm$ss';
  final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
  return '$h:$mm$ss ${t.hour < 12 ? 'am' : 'pm'}';
}

/// The big clock: terminal font with seconds. It ticks once a second on its own (never
/// rebuilding the whole launcher), inside a repaint boundary, and only while the
/// launcher is in front and the header is open (collapsed, it isn't built).
class _LiveClock extends StatefulWidget {
  const _LiveClock({
    required this.clock,
    required this.clock24,
    this.active = true,
  });
  final DateTime Function() clock;
  final bool clock24;
  final bool active;
  @override
  State<_LiveClock> createState() => _LiveClockState();
}

class _LiveClockState extends State<_LiveClock> with WidgetsBindingObserver {
  late DateTime _now = widget.clock();
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _schedule();
  }

  void _schedule() {
    _tick?.cancel();
    if (!widget.active) return;
    final now = widget.clock();
    // Wake just after the next second boundary, never more often.
    final wait = Duration(milliseconds: 1000 - now.millisecond + 20);
    _tick = Timer(wait, () {
      if (!mounted) return;
      setState(() => _now = widget.clock());
      _schedule();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      setState(() => _now = widget.clock());
      _schedule();
    } else {
      _tick?.cancel();
      _tick = null;
    }
  }

  @override
  void didUpdateWidget(covariant _LiveClock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      if (widget.active) {
        setState(() => _now = widget.clock());
        _schedule();
      } else {
        _tick?.cancel();
        _tick = null;
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = context.uiText.code.copyWith(
      fontSize: 72,
      height: 1,
      color: context.ui.text,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return RepaintBoundary(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          key: const ValueKey('clock-face'),
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              clockText(_now, widget.clock24, seconds: true),
              key: const ValueKey('clock-time'),
              style: style,
            ),
          ],
        ),
      ),
    );
  }
}

/// The terminal's close button: a 32 px circle, raised, with a hairline border.
class _CloseCircle extends StatelessWidget {
  const _CloseCircle({
    super.key,
    required this.semanticLabel,
    required this.onTap,
  });
  final String semanticLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 44,
    child: UiInteractive(
      onTap: onTap,
      semanticLabel: semanticLabel,
      builder: (_, state) => Center(
        child: Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: state.pressed ? context.ui.border : context.ui.surfaceRaised,
            border: Border.all(color: context.ui.border),
          ),
          child: Center(
            child: UiIcon(
              HugeIcons.strokeRoundedCancel01,
              size: 14,
              color: context.ui.text,
            ),
          ),
        ),
      ),
    ),
  );
}

/// The design's top of home: the banner row (banner left; gear and new-tab
/// buttons right) and the clock widget, which swipes over to a month calendar
/// while the time flies up next to the buttons. Only transforms move.
class _HomeWidgets extends StatefulWidget {
  const _HomeWidgets({
    required this.now,
    required this.weekStart,
    required this.banner,
    required this.glitch,
    required this.active,
    required this.clock24,
    required this.clock,
    required this.dateLine,
    this.homeCalendar = false,
    this.onHomeCalendarChanged,
    this.flights,
    this.onClock,
    this.onCalendar,
    this.onSettings,
    this.onNewTab,
    this.onWorkbook,
    this.calendarDots,
  });
  final DateTime now;
  final WeekStart weekStart;
  final String banner;
  final bool glitch;
  final bool active;
  final bool clock24;
  final DateTime Function() clock;
  final ({String weekday, String date}) dateLine;
  final bool homeCalendar;
  final ValueChanged<bool>? onHomeCalendarChanged;
  final _FlightRegistry? flights;
  final VoidCallback? onClock;
  final VoidCallback? onCalendar;
  final VoidCallback? onSettings;
  final VoidCallback? onNewTab;

  /// Opens Workbook; null while it isn't installed.
  final VoidCallback? onWorkbook;
  final _CalendarDots? calendarDots;

  static const rowHeight = 46.0;
  static const pagerHeight = 135.0;

  @override
  State<_HomeWidgets> createState() => _HomeWidgetsState();
}

class _HomeWidgetsState extends State<_HomeWidgets> {
  late final _pages = PageController(initialPage: widget.homeCalendar ? 1 : 0);
  late bool _shownCalendar = widget.homeCalendar;

  @override
  void initState() {
    super.initState();
    _pages.addListener(_loadDots);
    _loadDots();
  }

  @override
  void didUpdateWidget(_HomeWidgets old) {
    super.didUpdateWidget(old);
    if (widget.homeCalendar != old.homeCalendar &&
        widget.homeCalendar != _shownCalendar) {
      _shownCalendar = widget.homeCalendar;
      if (_pages.hasClients) {
        final target = widget.homeCalendar ? 1 : 0;
        if (_pages.page?.round() != target) _pages.jumpToPage(target);
      }
    }
    // A new month (or back in front after a stale mark) while on the calendar.
    _loadDots();
  }

  /// Asks for this month's event days once the calendar page is (mostly) in
  /// view; a map lookup when they are already known.
  void _loadDots() {
    final dots = widget.calendarDots;
    if (dots == null || _page < .5) return;
    dots.request(widget.now.year, widget.now.month);
  }

  @override
  void dispose() {
    _pages.removeListener(_loadDots);
    _pages.dispose();
    super.dispose();
  }

  double get _page => _pagerPosition(_pages);

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final bannerColumns = bannerColumnsFor(widget.banner.length.clamp(1, 8));
    // Seven letters' cells at 4.4 px: the design's 22 px banner.
    final bannerWidth = 4.4 * math.max(bannerColumns, bannerColumnsFor(7));
    return LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth;
        return SizedBox(
          height: _HomeWidgets.rowHeight + _HomeWidgets.pagerHeight,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                key: const ValueKey('banner-row'),
                left: 16,
                right: 16,
                top: 0,
                height: _HomeWidgets.rowHeight,
                child: Row(
                  children: [
                    SizedBox(
                      width: bannerWidth,
                      child: _FlightAnchor.wrap(
                        widget.flights,
                        'launcher/banner',
                        _AsciiBanner(
                          text: widget.banner,
                          glitch: widget.glitch,
                          active: widget.active,
                        ),
                      ),
                    ),
                    const Spacer(),
                    if (widget.onWorkbook != null) ...[
                      _RoundGlassButton(
                        key: const ValueKey('home-workbook'),
                        icon: HugeIcons.strokeRoundedNotebook01,
                        semanticLabel: 'workbook: every agent session',
                        onTap: widget.onWorkbook,
                      ),
                      const SizedBox(width: 8),
                    ],
                    _RoundGlassButton(
                      key: const ValueKey('home-settings'),
                      icon: HugeIcons.strokeRoundedSettings01,
                      semanticLabel: 'settings',
                      onTap: widget.onSettings,
                    ),
                    const SizedBox(width: 8),
                    _RoundGlassButton(
                      key: const ValueKey('home-new-tab'),
                      icon: HugeIcons.strokeRoundedComputerTerminal01,
                      semanticLabel: 'new terminal tab',
                      onTap: widget.onNewTab,
                    ),
                  ],
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                top: _HomeWidgets.rowHeight,
                height: _HomeWidgets.pagerHeight,
                child: PageView(
                  key: const ValueKey('home-widget-pager'),
                  controller: _pages,
                  clipBehavior: Clip.none,
                  onPageChanged: (page) {
                    final showCalendar = page == 1;
                    _shownCalendar = showCalendar;
                    widget.onHomeCalendarChanged?.call(showCalendar);
                  },
                  children: [
                    _ClockPage(
                      pages: _pages,
                      dateLine: widget.dateLine,
                      onTap: widget.onClock,
                    ),
                    _CalendarPage(
                      now: widget.now,
                      weekStart: widget.weekStart,
                      dots: widget.calendarDots,
                      onTap: widget.onCalendar,
                    ),
                  ],
                ),
              ),
              // The time, outside the pager so it stays when the calendar is in.
              // On the clock page it is centred under the banner row; as the
              // calendar slides in it flies up beside the buttons, shrinking.
              _FlyingTime(
                pages: _pages,
                width: w,
                from: 16 + bannerWidth,
                buttons: widget.onWorkbook == null ? 2 : 3,
                child: RepaintBoundary(
                  child: _FlightAnchor.wrap(
                    widget.flights,
                    'launcher/time',
                    _LiveClock(
                      clock: widget.clock,
                      clock24: widget.clock24,
                      active: widget.active,
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                top: _HomeWidgets.rowHeight + _HomeWidgets.pagerHeight - 8,
                height: 5,
                child: IgnorePointer(
                  child: AnimatedBuilder(
                    animation: _pages,
                    builder: (context, _) => CustomPaint(
                      painter: _PageDotsPainter(
                        page: _page,
                        on: t.primary,
                        off: LauncherPalette.cocoa.dim,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _PageDotsPainter extends CustomPainter {
  const _PageDotsPainter({
    required this.page,
    required this.on,
    required this.off,
  });
  final double page;
  final Color on;
  final Color off;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.width / 2;
    canvas.drawCircle(
      Offset(c - 5.5, 2.5),
      2.5,
      Paint()..color = Color.lerp(on, off, page)!,
    );
    canvas.drawCircle(
      Offset(c + 5.5, 2.5),
      2.5,
      Paint()..color = Color.lerp(off, on, page)!,
    );
  }

  @override
  bool shouldRepaint(_PageDotsPainter old) =>
      old.page != page || old.on != on || old.off != off;
}

/// Where the pager is: 0 on the clock, 1 on the calendar.
double _pagerPosition(PageController pages) =>
    pages.hasClients && pages.position.hasContentDimensions
    ? (pages.page ?? pages.initialPage.toDouble()).clamp(0.0, 1.0)
    : pages.initialPage.toDouble();

/// The time on home: big and centred under the banner row on the clock page;
/// as the calendar slides in it flies up into the banner row, left of the
/// buttons, at about a quarter of its size. A transform only. With the third
/// button it is smaller, and fades out on a phone too narrow for it to be read.
class _FlyingTime extends StatelessWidget {
  const _FlyingTime({
    required this.pages,
    required this.width,
    required this.from,
    required this.buttons,
    required this.child,
  });
  final PageController pages;
  final double width;

  /// Where the banner ends.
  final double from;
  final int buttons;
  final Widget child;

  static const height = 79.0;
  static const top = _HomeWidgets.rowHeight + 20;
  static const _small = .3;

  @override
  Widget build(BuildContext context) {
    final boxWidth = math.min(width - 32, 360.0);
    // The buttons are 40 wide, 8 apart, 16 from the edge; 10 px left of them.
    final end = width - 16 - buttons * 48 + 8 - 10;
    final fits = buttons == 2 ? _small : math.min(_small, (end - from) / boxWidth);
    final readable = fits >= .2;
    final small = readable ? fits : _small;
    return Positioned(
      left: (width - boxWidth) / 2,
      top: top,
      width: boxWidth,
      height: height,
      child: IgnorePointer(
        child: AnimatedBuilder(
          animation: pages,
          child: child,
          builder: (context, child) {
            final p = _pagerPosition(pages);
            if (p == 0) return child!;
            final e = Curves.easeInOutCubic.transform(p);
            // Rests right of centre, ending at the buttons, in the banner row.
            final restCentreX = end - boxWidth * small / 2;
            final dx = (restCentreX - width / 2) * e;
            final dy = (_HomeWidgets.rowHeight / 2 - (top + height / 2)) * e;
            final scale = 1 + (small - 1) * e;
            return Transform(
              transform: Matrix4.translationValues(dx, dy, 0)
                ..scaleByDouble(scale, scale, 1, 1),
              alignment: Alignment.center,
              child: readable
                  ? child
                  : Opacity(opacity: (1 - p * 2).clamp(0.0, 1.0), child: child),
            );
          },
        ),
      ),
    );
  }
}

/// The clock page: room for the time (drawn above the pager) and the date,
/// which fades as the calendar comes in. Tap opens the clock app.
class _ClockPage extends StatelessWidget {
  const _ClockPage({required this.pages, required this.dateLine, this.onTap});
  final PageController pages;
  final ({String weekday, String date}) dateLine;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return GestureDetector(
      key: const ValueKey('clock-pane'),
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Column(
        children: [
          const SizedBox(height: 20 + _FlyingTime.height + 2),
          AnimatedBuilder(
            animation: pages,
            builder: (context, child) => Opacity(
              opacity: (1 - _pagerPosition(pages) * 2).clamp(0.0, 1.0),
              child: child,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  dateLine.weekday,
                  style: context.uiText.code.copyWith(
                    fontSize: 14,
                    color: t.primary,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  dateLine.date,
                  style: context.uiText.code.copyWith(
                    fontSize: 12,
                    color: t.textMuted,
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

/// The calendar page: today large on the left, the month on the right.
class _CalendarPage extends StatelessWidget {
  const _CalendarPage({
    required this.now,
    required this.weekStart,
    this.dots,
    this.onTap,
  });
  final DateTime now;
  final WeekStart weekStart;
  final _CalendarDots? dots;
  final VoidCallback? onTap;

  static const _days = [
    '',
    'monday',
    'tuesday',
    'wednesday',
    'thursday',
    'friday',
    'saturday',
    'sunday',
  ];
  static const _months = [
    '',
    'jan',
    'feb',
    'mar',
    'apr',
    'may',
    'jun',
    'jul',
    'aug',
    'sep',
    'oct',
    'nov',
    'dec',
  ];

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final code = context.uiText.code;
    return GestureDetector(
      key: const ValueKey('calendar-pane'),
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(48, 10, 40, 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 8),
                Text(
                  _days[now.weekday],
                  style: code.copyWith(fontSize: 12, color: t.primary),
                ),
                Text(
                  '${now.day}',
                  style: code.copyWith(
                    fontSize: 56,
                    height: 1.2,
                    color: t.text,
                  ),
                ),
                Text(
                  '${_months[now.month]} ${now.year}',
                  style: code.copyWith(fontSize: 12, color: t.textMuted),
                ),
              ],
            ),
            const SizedBox(width: 24),
            Expanded(
              child: dots == null
                  ? _Calendar(now: now, weekStart: weekStart)
                  : ListenableBuilder(
                      listenable: dots!,
                      builder: (context, _) => _Calendar(
                        now: now,
                        weekStart: weekStart,
                        events: dots!.daysOf(now.year, now.month),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A 34 px round button on the wallpaper: the theme's glass (surface at
/// 72%), its icon in the accent.
class _RoundGlassButton extends StatelessWidget {
  const _RoundGlassButton({
    super.key,
    required this.icon,
    required this.semanticLabel,
    this.onTap,
  });
  final UiIconData icon;
  final String semanticLabel;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 40,
    child: UiInteractive(
      onTap: onTap,
      semanticLabel: semanticLabel,
      builder: (_, state) => Center(
        child: Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: (state.pressed ? context.ui.border : context.ui.surface)
                .withValues(alpha: .72),
          ),
          child: Center(
            child: UiIcon(
              icon,
              size: 18,
              color: onTap == null ? context.ui.textMuted : context.ui.primary,
            ),
          ),
        ),
      ),
    ),
  );
}
