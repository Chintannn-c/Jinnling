import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:highlight/highlight.dart' show highlight;
import 'package:jinnling/config/languages.dart';

const Map<String, String> _samples = {
  'python': 'def add(a: int, b: int) -> int:\n    return a + b\n',
  'javascript': 'const add = (a, b) => a + b;\nconsole.log(add(1, 2));\n',
  'typescript': 'export function add(a: number, b: number): number { return a + b; }\n',
  'java': 'public class Main { public static void main(String[] args) { System.out.println("hi"); } }\n',
  'c': '#include <stdio.h>\nint main(void) { printf("hi\\n"); return 0; }\n',
  'cpp': '#include <iostream>\nint main() { std::cout << "hi" << std::endl; }\n',
  'csharp': 'using System;\nclass Program { static void Main() => Console.WriteLine("hi"); }\n',
  'go': 'package main\nimport "fmt"\nfunc main() { fmt.Println("hi") }\n',
  'rust': 'fn main() { println!("hi"); }\n',
  'php': '<?php\nfunction add(\$a, \$b) { return \$a + \$b; }\n',
  'dart': 'void main() { print("hi"); }\n',
  'r': 'add <- function(a, b) { a + b }\nprint(add(1, 2))\n',
  'assembly': 'section .text\nglobal _start\n_start:\n    mov eax, 60\n    xor edi, edi\n    syscall\n',
  'kotlin': 'fun main() { println("hi") }\n',
  'swift': 'import Foundation\nfunc add(_ a: Int, _ b: Int) -> Int { a + b }\n',
  'sql': 'SELECT id, name FROM users WHERE active = TRUE ORDER BY id;\n',
  'ruby': 'def add(a, b)\n  a + b\nend\nputs add(1, 2)\n',
  'scala': 'object Main extends App { println("hi") }\n',
  'bash': '#!/usr/bin/env bash\necho "hello world"\n',
  'matlab': 'function y = sq(x)\n  y = x.^2;\nend\n',
};

void main() {
  test('AppLanguages defines all 20 languages with extensions, names, and valid highlight keys', () {
    expect(AppLanguages.all.length, 20);
    expect(_samples.keys.toSet(), AppLanguages.all.map((l) => l.id).toSet());

    for (final lang in AppLanguages.all) {
      expect(lang.name.isNotEmpty, isTrue, reason: '${lang.id} name');
      expect(lang.extensions.isNotEmpty, isTrue, reason: '${lang.id} extensions');
      expect(AppLanguages.primaryExtension(lang.id), lang.extensions.first);
      expect(AppLanguages.fromExtension('file.${lang.extensions.first}')?.id, lang.id);

      // Run real syntax highlighting on one sample per language.
      final res = highlight.parse(
        _samples[lang.id]!,
        language: AppLanguages.highlightId(lang.id),
      );
      expect(res.nodes, isNotEmpty, reason: '${lang.id} highlight produced no nodes');
    }

    // Aliases and ARM Assembly target resolve cleanly.
    expect(AppLanguages.find('c#')?.id, 'csharp');
    expect(AppLanguages.find('c++')?.id, 'cpp');
    expect(AppLanguages.find('flutter')?.id, 'dart');
    expect(AppLanguages.find('x86-64')?.id, 'assembly');
    expect(AppLanguages.highlightId('arm'), 'armasm');
    expect(AppLanguages.highlightId('x86-64'), 'x86asm');

    // Only Python and JavaScript are runnable in the backend sandbox.
    final runnable = AppLanguages.all.where((l) => l.runnable).map((l) => l.id).toList();
    expect(runnable, ['python', 'javascript']);
  });
}
