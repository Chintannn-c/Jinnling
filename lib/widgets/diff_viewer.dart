import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../theme/app_palette.dart';

class DiffViewer extends StatelessWidget {
  final String diff;
  final bool isDark;

  const DiffViewer({
    super.key,
    required this.diff,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    final lines = diff.split('\n');
    
    // Parse line numbers
    int oldLine = 0;
    int newLine = 0;
    
    List<Map<String, dynamic>> parsedLines = [];
    final headerRegex = RegExp(r'^@@ \-(\d+),?\d* \+(\d+),?\d* @@');

    for (var line in lines) {
      if (line.isEmpty) continue;
      
      String type = 'normal';
      String? oldNum;
      String? newNum;
      String displayContent = line;
      
      final match = headerRegex.firstMatch(line);
      if (match != null) {
        oldLine = int.parse(match.group(1)!);
        newLine = int.parse(match.group(2)!);
        type = 'header';
      } else if (line.startsWith('+') && !line.startsWith('+++')) {
        type = 'addition';
        newNum = (newLine++).toString();
        displayContent = line.substring(1);
      } else if (line.startsWith('-') && !line.startsWith('---')) {
        type = 'deletion';
        oldNum = (oldLine++).toString();
        displayContent = line.substring(1);
      } else if (line.startsWith('@@')) {
        type = 'header';
      } else if (line.startsWith(' ') || line.trim().isEmpty || (!line.startsWith('+') && !line.startsWith('-') && !line.startsWith('@@') && !line.startsWith('index') && !line.startsWith('diff'))) {
        type = 'context';
        oldNum = (oldLine++).toString();
        newNum = (newLine++).toString();
        if (line.startsWith(' ')) {
          displayContent = line.substring(1);
        }
      } else {
        type = 'meta'; // diff, index, ---, +++
      }
      
      parsedLines.add({
        'content': displayContent,
        'raw': line,
        'type': type,
        'oldNum': oldNum ?? '',
        'newNum': newNum ?? '',
      });
    }

    final palette = AppPalette.of(context);
    return Container(
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.border),
      ),
      clipBehavior: Clip.hardEdge,
      child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: MediaQuery.of(context).size.width - 64,
            ),
            child: parsedLines.length > 40
                ? SizedBox(
                    height: 420,
                    width: MediaQuery.of(context).size.width - 64,
                    child: ListView.builder(
                      itemCount: parsedLines.length,
                      itemBuilder: (context, index) =>
                          _buildDiffRow(palette, parsedLines[index]),
                    ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: parsedLines
                        .map((pLine) => _buildDiffRow(palette, pLine))
                        .toList(),
                  ),
          ),
        ),
    );
  }

  Widget _buildDiffRow(AppPalette palette, Map<String, dynamic> pLine) {
    final String content = pLine['content'];
    final String raw = pLine['raw'];
    final String type = pLine['type'];
    final String oldNum = pLine['oldNum'];
    final String newNum = pLine['newNum'];

    Color? rowBgColor;
    Color codeColor = palette.text;
    Color gutterBgColor = palette.chipSurface;
    Color gutterTextColor = palette.muted;

    String symbol = ' ';
    if (type == 'addition') {
      rowBgColor = palette.success.withValues(alpha: 0.12);
      codeColor = palette.success;
      gutterBgColor = palette.success.withValues(alpha: 0.2);
      gutterTextColor = palette.success;
      symbol = '+';
    } else if (type == 'deletion') {
      rowBgColor = palette.danger.withValues(alpha: 0.12);
      codeColor = palette.danger;
      gutterBgColor = palette.danger.withValues(alpha: 0.2);
      gutterTextColor = palette.danger;
      symbol = '-';
    } else if (type == 'header') {
      rowBgColor = palette.accent.withValues(alpha: 0.08);
      codeColor = palette.accent;
    } else if (type == 'meta') {
      rowBgColor = palette.chipSurface;
      codeColor = palette.muted;
    }

    return Container(
      color: rowBgColor,
      child: Row(
        children: [
          Container(
            width: 44,
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
            color: gutterBgColor,
            alignment: Alignment.centerRight,
            child: Text(
              oldNum,
              style: GoogleFonts.jetBrainsMono(fontSize: 10.5, color: gutterTextColor),
            ),
          ),
          Container(
            width: 44,
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
            color: gutterBgColor,
            alignment: Alignment.centerRight,
            child: Text(
              newNum,
              style: GoogleFonts.jetBrainsMono(fontSize: 10.5, color: gutterTextColor),
            ),
          ),
          Container(
            width: 24,
            padding: const EdgeInsets.symmetric(vertical: 4),
            alignment: Alignment.center,
            child: Text(
              symbol,
              style: GoogleFonts.jetBrainsMono(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: codeColor.withValues(alpha: 0.8),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            type == 'header' || type == 'meta' ? raw : content,
            style: GoogleFonts.jetBrainsMono(
              fontSize: 11.5,
              height: 1.5,
              color: codeColor,
            ),
          ),
        ],
      ),
    );
  }
}
