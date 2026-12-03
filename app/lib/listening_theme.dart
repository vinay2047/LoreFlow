import 'package:flutter/material.dart';

import 'library.dart';

ThemeData listeningTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final colors = ColorScheme.fromSeed(
    seedColor: const Color(0xff626b3e),
    brightness: brightness,
    primary: dark ? const Color(0xffcbd69e) : const Color(0xff46532d),
    onPrimary: dark ? const Color(0xff263217) : const Color(0xfffbf9ed),
    primaryContainer: dark ? const Color(0xff373e2b) : const Color(0xffdce3c9),
    onPrimaryContainer: dark
        ? const Color(0xffe1e8cf)
        : const Color(0xff2b361d),
    tertiaryContainer: dark ? const Color(0xff4f372a) : const Color(0xfff2dac2),
    onTertiaryContainer: dark
        ? const Color(0xfff4d9c4)
        : const Color(0xff563b2a),
    surface: dark ? const Color(0xff23251e) : const Color(0xfffaf4e8),
    onSurface: dark ? const Color(0xfff2eddf) : const Color(0xff2a2e23),
    onSurfaceVariant: dark ? const Color(0xffc9c7b8) : const Color(0xff5a5a4b),
    surfaceContainerLow: dark
        ? const Color(0xff2d3026)
        : const Color(0xfff2e9d9),
    surfaceContainer: dark ? const Color(0xff323429) : const Color(0xffefe5d3),
    surfaceContainerHigh: dark
        ? const Color(0xff393c30)
        : const Color(0xffebe0cc),
    outlineVariant: dark ? const Color(0xff7d816a) : const Color(0xffa9a48f),
  );
  final base = ThemeData(colorScheme: colors);
  return base.copyWith(
    appBarTheme: AppBarTheme(
      backgroundColor: colors.surface,
      foregroundColor: colors.onSurface,
      titleTextStyle: base.textTheme.titleLarge?.copyWith(
        color: colors.onSurface,
        fontWeight: FontWeight.w700,
      ),
    ),
    textTheme: base.textTheme.copyWith(
      displaySmall: base.textTheme.displaySmall?.copyWith(
        fontFamily: 'Literata',
        fontWeight: FontWeight.w600,
        letterSpacing: -1.1,
      ),
      headlineSmall: base.textTheme.headlineSmall?.copyWith(
        fontFamily: 'Literata',
        fontWeight: FontWeight.w600,
        height: 1.2,
      ),
      titleLarge: base.textTheme.titleLarge?.copyWith(
        fontFamily: 'Literata',
        fontWeight: FontWeight.w600,
      ),
      titleMedium: base.textTheme.titleMedium?.copyWith(
        fontWeight: FontWeight.w700,
        height: 1.25,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: colors.surface,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
    ),
    sliderTheme: base.sliderTheme.copyWith(
      inactiveTrackColor: colors.outlineVariant,
      padding: const EdgeInsets.symmetric(horizontal: 8),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  );
}

class BookCover extends StatelessWidget {
  const BookCover({super.key, required this.book, this.radius = 12});

  final Book book;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final asset = switch (book.key.bookId) {
      'blue-carbuncle' => 'blue-carbuncle',
      'engineers-thumb' => 'engineers-thumb',
      _ => null,
    };
    final fallback = ColoredBox(
      color: colors.secondaryContainer,
      child: Center(
        child: Icon(
          Icons.auto_stories_outlined,
          color: colors.onSecondaryContainer,
        ),
      ),
    );
    return ExcludeSemantics(
      child: AspectRatio(
        aspectRatio: 1,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: asset == null
              ? fallback
              : Image.asset(
                  'assets/covers/$asset.jpg',
                  fit: BoxFit.cover,
                  errorBuilder: (context, error, stackTrace) => fallback,
                ),
        ),
      ),
    );
  }
}
