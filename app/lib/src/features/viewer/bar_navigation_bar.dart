import 'package:fermata_core/fermata_core.dart';
import 'package:flutter/material.dart';

/// The viewer's navigation footer.
///
/// Exists as its own widget rather than inline in the viewer screen so the bar
/// mode logic can be widget-tested directly. Every decision it makes about
/// whether a control is enabled, or what number to print, comes from
/// [BarNavigator] in `fermata_core`, so those tests need no database, no
/// repository and no PDF.
///
/// [barMode] is tri-state on purpose:
///
///  * `null`  — detection has not run or is still running. Shows the "Find bars"
///    affordance and does not pretend to know a bar count.
///  * `false` — detection ran and found no staff. Page stepping, page numbers.
///  * `true`  — bars were found. Bar stepping is *available*.
///
  /// Note that last line: available, not active. Whether bar stepping is
  /// currently on is [barStepping], a separate flag, because conflating the two
  /// was issue #5. With one field, turning bar mode off set `barMode` to
  /// `false`, which the footer then read as "detection found no staff", so one
  /// round trip through the toggle erased the fact that the score had bars at
  /// all and could leave the cursor on a page with no bar in it.
  class BarNavigationBar extends StatelessWidget {
  const BarNavigationBar({
    super.key,
    required this.currentPage,
    required this.pageCount,
    required this.barMode,
    required this.barStepping,
    required this.cursor,
    required this.layouts,
    required this.onStepPage,
    required this.onStepBar,
    required this.onJumpToPage,
    required this.onDetect,
    required this.onToggleMode,
  });

  /// Zero-based index of the page on screen.
  final int currentPage;
  final int pageCount;

  /// See the class doc for the three cases.
  final bool? barMode;

  /// Whether the chevrons step by bar right now.
  ///
  /// Kept apart from [barMode] so that switching bar mode *off* is not
  /// indistinguishable from detection having found nothing. Only ever true when
  /// [barMode] is true, which the caller guarantees and this widget enforces by
  /// disabling the toggle otherwise.
  final bool barStepping;

  final BarCursor cursor;
  final List<BarLayout> layouts;

  final ValueChanged<int> onStepPage;
  final ValueChanged<int> onStepBar;
  final ValueChanged<int> onJumpToPage;
  final VoidCallback onDetect;

  /// Swaps between page stepping and bar stepping.
  ///
  /// Separate from [onStepPage] on purpose: this is a mode change, not a step,
  /// and folding it into a step callback would mean passing a magic delta that
  /// means "step nowhere and switch" — the kind of overload that reads as a bug
  /// later.
  final VoidCallback onToggleMode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bars = barStepping;
    // Whether bar mode can be switched on at all. Offering a toggle that leads
    // nowhere is the thing the scan case has to avoid, and a disabled button
    // still says "we looked" where hiding it would not.
    final canStepBars = barMode ?? false;

    // A phone in landscape has roughly 190dp of body height once the app bar is
    // accounted for. The two rows that read well in portrait would eat a fifth
    // of the page there, so landscape collapses to a single row.
    final compact = MediaQuery.orientationOf(context) == Orientation.landscape;

    return Padding(
      padding: compact
          ? const EdgeInsets.fromLTRB(8, 2, 8, 2)
          : const EdgeInsets.fromLTRB(12, 8, 12, 12),
      child: compact
          ? Row(
              children: [
                _stepButton(compact: true, forward: false),
                Expanded(child: _positionButton(context, compact: true)),
                _stepButton(compact: true, forward: true),
                const SizedBox(width: 4),
                _modeButton(compact: true, canStepBars: canStepBars),
              ],
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    _stepButton(compact: false, forward: false),
                    _positionButton(context, compact: false),
                    _stepButton(compact: false, forward: true),
                  ],
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    if (barMode == null)
                      Flexible(
                        child: Text(
                          'Looking for bars...',
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall,
                        ),
                      )
                    else if (bars)
                      // Only worth a line when it says something the label does
                      // not: in bar mode the label is a bar number, not a page
                      // number. In page mode the two would be identical.
                      Flexible(
                        child: Text(
                          'Page ${currentPage + 1} of $pageCount',
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall,
                        ),
                      )
                    else
                      const SizedBox.shrink(),
                    _modeButton(compact: false, canStepBars: canStepBars),
                  ],
                ),
              ],
            ),
    );
  }

  /// The chevron that steps one page or one bar.
  Widget _stepButton({required bool compact, required bool forward}) {
    final bars = barStepping;
    final enabled = bars
        ? (forward
              ? !BarNavigator.isLast(cursor, layouts)
              : !BarNavigator.isFirst(cursor, layouts))
        : (forward ? currentPage < pageCount - 1 : currentPage > 0);

    return IconButton(
      tooltip: bars
          ? (forward ? 'Next bar' : 'Previous bar')
          : (forward ? 'Next page' : 'Previous page'),
      visualDensity: compact ? VisualDensity.compact : null,
      onPressed: enabled
          ? () => (bars ? onStepBar : onStepPage)(forward ? 1 : -1)
          : null,
      icon: Icon(
        forward ? Icons.chevron_right_rounded : Icons.chevron_left_rounded,
      ),
    );
  }

  /// The page/bar number, which is also the page picker.
  Widget _positionButton(BuildContext context, {required bool compact}) {
    final bars = barStepping;
    // A score with no staff has no bar numbers, so this stays on pages rather
    // than inventing a count.
    final position = BarNavigator.positionIn(cursor, layouts);

    return TextButton(
      onPressed: () => _showPicker(context),
      style: compact
          ? TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            )
          : null,
      child: Text(
        bars && position != null
            ? 'Bar ${position.current} / ${position.total}'
            : '${currentPage + 1} / $pageCount',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }

  /// "Find bars" before detection has run, the page/bar toggle afterwards.
  Widget _modeButton({required bool compact, required bool canStepBars}) {
    final style = compact
        ? TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 8),
          )
        : null;

    if (barMode == null) {
      return TextButton.icon(
        onPressed: onDetect,
        style: style,
        icon: const Icon(Icons.search_rounded, size: 18),
        label: const Text('Find bars'),
      );
    }
    return TextButton.icon(
      onPressed: canStepBars ? onToggleMode : null,
      style: style,
      icon: Icon(
        barStepping
            ? Icons.horizontal_rule_rounded
            : Icons.menu_book_outlined,
        size: 18,
      ),
      label: Text(barStepping ? 'By page' : 'By bar'),
    );
  }

  void _showPicker(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: pageCount,
          itemBuilder: (_, index) {
            final layout = index < layouts.length ? layouts[index] : null;
            return ListTile(
              title: Text('Page ${index + 1}'),
              // Saying "no bars" rather than omitting the line keeps the list
              // honest about why bar mode fell back to pages on this score.
              subtitle: Text(
                layout != null && layout.hasStaff
                    ? '${layout.barCount} bars'
                    : 'No bars detected',
              ),
              selected: index == currentPage,
              onTap: () {
                onJumpToPage(index);
                Navigator.of(sheetContext).pop();
              },
            );
          },
        ),
      ),
    );
  }
}