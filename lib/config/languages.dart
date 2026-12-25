/// Single central configuration for the 20 supported programming languages:
/// display name, file extensions, highlight.js key (verified against
/// `highlight-0.7.0`), aliases, and whether sandbox execution is supported.
class AppLanguage {
  final String id;
  final String name;
  final List<String> extensions;
  final String highlight;
  final List<String> aliases;
  final bool runnable;

  const AppLanguage({
    required this.id,
    required this.name,
    required this.extensions,
    required this.highlight,
    this.aliases = const [],
    this.runnable = false,
  });
}

abstract final class AppLanguages {
  static const List<AppLanguage> all = [
    AppLanguage(id: 'python', name: 'Python', extensions: ['py'], highlight: 'python', aliases: ['py'], runnable: true),
    AppLanguage(id: 'javascript', name: 'JavaScript', extensions: ['js', 'mjs', 'cjs', 'jsx'], highlight: 'javascript', aliases: ['js', 'node'], runnable: true),
    AppLanguage(id: 'typescript', name: 'TypeScript', extensions: ['ts', 'tsx'], highlight: 'typescript', aliases: ['ts']),
    AppLanguage(id: 'java', name: 'Java', extensions: ['java'], highlight: 'java'),
    AppLanguage(id: 'c', name: 'C', extensions: ['c', 'h'], highlight: 'cpp'),
    AppLanguage(id: 'cpp', name: 'C++', extensions: ['cpp', 'cc', 'cxx', 'hpp', 'hh'], highlight: 'cpp', aliases: ['c++']),
    AppLanguage(id: 'csharp', name: 'C#', extensions: ['cs'], highlight: 'cs', aliases: ['c#', 'cs']),
    AppLanguage(id: 'go', name: 'Go', extensions: ['go'], highlight: 'go', aliases: ['golang']),
    AppLanguage(id: 'rust', name: 'Rust', extensions: ['rs'], highlight: 'rust', aliases: ['rs']),
    AppLanguage(id: 'php', name: 'PHP', extensions: ['php'], highlight: 'php'),
    AppLanguage(id: 'dart', name: 'Dart / Flutter', extensions: ['dart'], highlight: 'dart', aliases: ['flutter']),
    AppLanguage(id: 'r', name: 'R', extensions: ['r'], highlight: 'r'),
    AppLanguage(id: 'assembly', name: 'Assembly', extensions: ['asm', 's'], highlight: 'x86asm', aliases: ['asm', 'x86', 'x86-64', 'x86_64', 'x86asm', 'arm', 'armasm', 'riscv', 'risc-v']),
    AppLanguage(id: 'kotlin', name: 'Kotlin', extensions: ['kt', 'kts'], highlight: 'kotlin', aliases: ['kt']),
    AppLanguage(id: 'swift', name: 'Swift', extensions: ['swift'], highlight: 'swift'),
    AppLanguage(id: 'sql', name: 'SQL', extensions: ['sql', 'psql', 'sqlite'], highlight: 'sql'),
    AppLanguage(id: 'ruby', name: 'Ruby', extensions: ['rb'], highlight: 'ruby', aliases: ['rb']),
    AppLanguage(id: 'scala', name: 'Scala', extensions: ['scala'], highlight: 'scala'),
    AppLanguage(id: 'bash', name: 'Bash', extensions: ['sh', 'bash', 'zsh'], highlight: 'bash', aliases: ['sh', 'shell', 'zsh']),
    AppLanguage(id: 'matlab', name: 'MATLAB', extensions: ['mat', 'm'], highlight: 'matlab'),
  ];

  static final Map<String, AppLanguage> _byKey = {
    for (final lang in all) ...{
      lang.id: lang,
      for (final a in lang.aliases) a: lang,
    },
  };

  static final Map<String, AppLanguage> _byExt = {
    for (final lang in all)
      for (final ext in lang.extensions) ext: lang,
  };

  static AppLanguage? find(String raw) => _byKey[raw.trim().toLowerCase()];

  static AppLanguage? fromExtension(String filenameOrExt) {
    final lower = filenameOrExt.trim().toLowerCase();
    final dot = lower.lastIndexOf('.');
    final ext = dot == -1 ? lower : lower.substring(dot + 1);
    return _byExt[ext];
  }

  static String highlightId(String raw) {
    final lower = raw.trim().toLowerCase();
    if (lower == 'arm' || lower == 'armasm') return 'armasm';
    return find(lower)?.highlight ?? lower;
  }

  static String primaryExtension(String raw) => find(raw)?.extensions.first ?? 'txt';

  static bool canExecute(String raw) => find(raw)?.runnable ?? false;

  static String displayName(String raw) =>
      find(raw)?.name ?? (raw.trim().isEmpty ? 'code' : raw.trim().toLowerCase());
}
