import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:webview_flutter/webview_flutter.dart';
import '../theme/app_palette.dart';
import 'code_block.dart';
import 'design/app_primitives.dart';

class DiagramRenderer extends StatefulWidget {
  final String diagramCode;
  final bool isStreaming;
  final Color agentColor;

  const DiagramRenderer({
    super.key,
    required this.diagramCode,
    required this.isStreaming,
    required this.agentColor,
  });

  @override
  State<DiagramRenderer> createState() => _DiagramRendererState();
}

class _DiagramRendererState extends State<DiagramRenderer> {
  WebViewController? _controller;
  bool _isWebViewReady = false;

  @override
  void initState() {
    super.initState();
    final isMobile = defaultTargetPlatform == TargetPlatform.iOS || defaultTargetPlatform == TargetPlatform.android;
    if (!kIsWeb && isMobile) {
      try {
        _controller = WebViewController()
          ..setJavaScriptMode(JavaScriptMode.unrestricted)
          ..setBackgroundColor(Colors.transparent)
          ..setNavigationDelegate(
            NavigationDelegate(
              onPageFinished: (String url) {
                if (mounted) {
                  setState(() {
                    _isWebViewReady = true;
                  });
                  _renderDiagram();
                }
              },
            ),
          )
          ..loadHtmlString(_buildHtml());
      } catch (e) {
        debugPrint("Failed to initialize WebViewController: $e");
        _controller = null;
      }
    }
  }

  @override
  void didUpdateWidget(covariant DiagramRenderer oldWidget) {
    super.didUpdateWidget(oldWidget);
    // If stream completed or code changed substantially
    if ((oldWidget.isStreaming && !widget.isStreaming) || 
        (!widget.isStreaming && oldWidget.diagramCode != widget.diagramCode)) {
      if (_isWebViewReady) {
        _renderDiagram();
      }
    }
  }

  String _buildHtml() {
    return '''
    <!DOCTYPE html>
    <html lang="en">
    <head>
      <meta charset="UTF-8">
      <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=5.0, user-scalable=yes">
      <script src="https://cdn.jsdelivr.net/npm/mermaid@10.6.1/dist/mermaid.min.js"></script>
      <style>
        body, html { margin: 0; padding: 0; width: 100%; height: 100%; display: flex; justify-content: center; align-items: center; background-color: transparent; }
        .mermaid { width: 100%; height: 100%; display: flex; justify-content: center; align-items: center; overflow: auto; padding: 10px; box-sizing: border-box; }
        svg { max-width: 100%; height: auto; }
      </style>
    </head>
    <body>
      <div class="mermaid" id="diagram-container"></div>
      <script>
        mermaid.initialize({
          startOnLoad: false,
          theme: 'dark',
          securityLevel: 'strict',
          fontFamily: 'Inter, sans-serif'
        });

        function sanitizeSvg(rawSvg) {
          const parser = new DOMParser();
          const doc = parser.parseFromString(rawSvg, 'image/svg+xml');
          doc.querySelectorAll('script, foreignObject').forEach(el => el.remove());
          doc.querySelectorAll('*').forEach(el => {
            for (const attr of Array.from(el.attributes)) {
              const name = attr.name.toLowerCase();
              const val = (attr.value || '').trim().toLowerCase();
              if (name.startsWith('on') || val.startsWith('javascript:')) {
                el.removeAttribute(attr.name);
              }
            }
          });
          return doc.documentElement ? doc.documentElement.outerHTML : '';
        }
        
        async function renderGraph(graphDefinition) {
          try {
            const container = document.getElementById('diagram-container');
            // Remove code block backticks if they are passed accidentally
            graphDefinition = graphDefinition.replace(/^```mermaid\\s*/, '').replace(/```\\s*\$/, '');
            const { svg } = await mermaid.render('graphDiv', graphDefinition);
            container.innerHTML = sanitizeSvg(svg);
          } catch (error) {
            const errBox = document.createElement('div');
            errBox.style.cssText = 'color:#ff4b4b;font-family:sans-serif;text-align:center;';
            const h4 = document.createElement('h4');
            h4.textContent = 'Syntax Error in Diagram';
            const pre = document.createElement('pre');
            pre.style.cssText = 'font-size:10px;color:#ccc;text-align:left;';
            pre.textContent = error && error.message ? error.message : String(error);
            errBox.appendChild(h4);
            errBox.appendChild(pre);
            const container = document.getElementById('diagram-container');
            container.innerHTML = '';
            container.appendChild(errBox);
          }
        }
      </script>
    </body>
    </html>
    ''';
  }

  void _renderDiagram() {
    if (widget.diagramCode.isEmpty) return;
    if (_controller == null) return;
    
    // Clean code for javascript injection
    final cleanCode = widget.diagramCode
      .replaceAll('\\', '\\\\')
      .replaceAll('`', '\\`')
      .replaceAll('\$', '\\\$');
    
    _controller!.runJavaScript("renderGraph(`$cleanCode`);");
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    if (widget.isStreaming) {
      return _buildSkeleton(palette);
    }

    if (kIsWeb || _controller == null) {
      return CodeBlock(
        code: widget.diagramCode,
        language: 'mermaid',
        isDark: palette.isDark,
      );
    }

    return Container(
      height: 340,
      margin: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: WebViewWidget(controller: _controller!),
    );
  }

  Widget _buildSkeleton(AppPalette palette) {
    return AppCard(
      radius: 12,
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(24),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: palette.accent,
            ),
          ),
          const SizedBox(width: 12),
          Text(
            'Building diagram...',
            style: GoogleFonts.inter(
              color: palette.muted,
              fontWeight: FontWeight.w500,
              fontSize: 13.5,
            ),
          ),
        ],
      ),
    );
  }
}
