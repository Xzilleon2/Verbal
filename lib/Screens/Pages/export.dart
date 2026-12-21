import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:cross_file/cross_file.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

import 'package:verbal/Services/transcription_queue.dart';
import 'package:verbal/Services/transcription_service.dart';

/// Verbal export screen: turns a finished transcript into a file and shares it.
///
/// pubspec.yaml:
///   pdf: ^3.11.0          (builds the PDF)
///   archive: ^4.0.0       (zips the Word .docx; ^3.x also works)
///   share_plus: ^13.0.0   (system share sheet: save to Files, Drive, email...)
///   cross_file: ^0.3.4    (XFile, used by share_plus)
///   path_provider         (already used by the queue)
/// (If pub.dev has newer versions, use those. share_plus 11+ uses
/// `SharePlus.instance.share(ShareParams(...))`, as below.)
///
/// Route arguments: {'jobId': String, 'title': String} (sent by the Transcript
/// page). Without a jobId the newest finished transcript is selected. "Change"
/// lets you pick any other finished transcript.
///
/// The text has one block per segment:
///
///   Title
///   Nov 4 · 42:08 · English
///
///   [00:00]            <- timestamp
///   Text of the segment
///
/// The file is built from the saved transcript, so your edits are included.
///
/// Formats: TXT, DOCX, PDF, SRT, VTT, JSON.
/// PDF note: the built-in PDF font covers Latin letters only; other scripts
/// (Chinese, Arabic, ...) would need an embedded font, so those characters are
/// replaced by "?" in the PDF. Every other format keeps all characters.
class ExportPage extends StatefulWidget {
  const ExportPage({super.key});

  static const String backRoute = '/transcript';

  @override
  State<ExportPage> createState() => _ExportPageState();
}

class _C {
  static const Color bg = Color(0xFF171916);
  static const Color secondaryBg = Color(0xFF22251F);
  static const Color card = Color(0xFF292C25);
  static const Color accent = Color(0xFFA7B77A);
  static const Color accent2 = Color(0xFF89966A);
  static const Color text = Color(0xFFF1EFE5);
  static const Color textSecondary = Color(0xFFA6A79D);
  static const Color muted = Color(0xFF92968A);
  static const Color divider = Color(0xFF383B33);
  static const Color error = Color(0xFFE0907A);
}

enum _Phase { idle, working, done }

class _Fmt {
  final String id; // also the file extension
  final String label;
  final String sub;
  final String mime;
  const _Fmt(this.id, this.label, this.sub, this.mime);
}

class _Blk {
  final double start;
  final String text;
  const _Blk(this.start, this.text);
}

class _Cue {
  final double start;
  final double end;
  final String text;
  const _Cue(this.start, this.end, this.text);
}

class _ExportPageState extends State<ExportPage> with TickerProviderStateMixin {
  static const List<_Fmt> _formats = [
    _Fmt('txt', 'TXT', 'Plain text', 'text/plain'),
    _Fmt('docx', 'DOCX', 'Word document',
        'application/vnd.openxmlformats-officedocument.wordprocessingml.document'),
    _Fmt('pdf', 'PDF', 'Print ready', 'application/pdf'),
    _Fmt('srt', 'SRT', 'Subtitles', 'application/x-subrip'),
    _Fmt('vtt', 'VTT', 'Web subtitles', 'text/vtt'),
    _Fmt('json', 'JSON', 'Word data', 'application/json'),
  ];
  static const List<String> _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
  ];

  final TranscriptQueue _queue = TranscriptQueue.instance;

  late final AnimationController _intro;
  late final AnimationController _pop;

  // selected transcript
  bool _loading = true;
  bool _argsRead = false;
  QueueTranscript? _job;
  Transcript? _t;
  String? _error;

  // options
  _Fmt _format = _formats[2];
  bool _timestamps = true;
  bool _header = true;

  // state
  _Phase _phase = _Phase.idle;
  bool _copied = false;
  String? _notice;
  Timer? _resetT;
  Timer? _copyT;

  bool get _isSub => _format.id == 'srt' || _format.id == 'vtt';
  bool get _isJson => _format.id == 'json';

  @override
  void initState() {
    super.initState();
    _intro = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 1400))
      ..forward();
    _pop = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 500));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_argsRead) return;
    _argsRead = true;
    final Object? a = ModalRoute.of(context)?.settings.arguments;
    String? jobId;
    if (a is Map) {
      final id = a['jobId']?.toString() ?? '';
      jobId = id.isEmpty ? null : id;
    }
    _init(jobId);
  }

  @override
  void dispose() {
    _resetT?.cancel();
    _copyT?.cancel();
    _intro.dispose();
    _pop.dispose();
    super.dispose();
  }

  // ---------- loading ----------

  Future<void> _init(String? jobId) async {
    await _queue.ensureLoaded();
    QueueTranscript? job = jobId == null ? null : _queue.byId(jobId);
    job ??= _queue.completed.isEmpty ? null : _queue.completed.first;
    if (job == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    await _select(job);
  }

  Future<void> _select(QueueTranscript job) async {
    setState(() {
      _loading = true;
      _error = null;
      _notice = null;
    });
    final t = await _queue.loadTranscript(job.id);
    if (!mounted) return;
    setState(() {
      _job = job;
      _t = t;
      _loading = false;
      _error = t == null ? 'This transcript could not be loaded.' : null;
    });
  }

  Future<void> _change() async {
    final jobs = _queue.completed;
    if (jobs.isEmpty) return;
    final picked = await showModalBottomSheet<QueueTranscript>(
      context: context,
      backgroundColor: _C.secondaryBg,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      builder: (c) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.of(context).size.height * 0.7),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Choose a transcript',
                    style: TextStyle(
                        fontFamily: 'Newsreader',
                        fontFamilyFallback: ['Georgia', 'serif'],
                        fontSize: 24,
                        color: _C.text)),
                const SizedBox(height: 8),
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: jobs.length,
                    separatorBuilder: (_, __) =>
                        const Divider(height: 1, color: _C.divider),
                    itemBuilder: (_, i) {
                      final j = jobs[i];
                      final on = j.id == _job?.id;
                      return InkWell(
                        onTap: () => Navigator.pop(c, j),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(j.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                            fontWeight: FontWeight.w500,
                                            color: _C.text)),
                                    const SizedBox(height: 2),
                                    Text(_jobMeta(j),
                                        style: const TextStyle(
                                            fontSize: 12, color: _C.muted)),
                                  ],
                                ),
                              ),
                              if (on)
                                const Icon(Icons.check,
                                    size: 18, color: _C.accent),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (picked != null && picked.id != _job?.id) _select(picked);
  }

  // ---------- text building ----------

  String _two(int n) => n.toString().padLeft(2, '0');

  String _clock(double s) {
    final t = s.floor();
    final h = t ~/ 3600;
    final m = (t % 3600) ~/ 60;
    final ss = t % 60;
    return h > 0 ? '$h:${_two(m)}:${_two(ss)}' : '${_two(m)}:${_two(ss)}';
  }

  String _dur(double sec) {
    if (sec <= 0) return '';
    final t = sec.round();
    final h = t ~/ 3600;
    final m = (t % 3600) ~/ 60;
    final s = t % 60;
    if (h > 0) return '$h h ${_two(m)} min';
    if (m > 0) return '$m min';
    return '$s s';
  }

  String _lang(String l) =>
      l.isEmpty ? '' : l[0].toUpperCase() + l.substring(1);

  String _jobMeta(QueueTranscript j) {
    final d = j.finishedAt ?? j.createdAt;
    return [
      '${_months[d.month - 1]} ${d.day}',
      _dur(j.durationSec ?? 0),
      _lang(j.language ?? ''),
    ].where((e) => e.isNotEmpty).join(' · ');
  }

  String get _title => _job?.title ?? 'Transcript';

  String get _metaLine {
    final j = _job;
    final t = _t;
    if (j == null || t == null) return '';
    final d = j.finishedAt ?? j.createdAt;
    return [
      '${_months[d.month - 1]} ${d.day}, ${d.year}',
      _dur(t.duration),
      _lang(t.language),
    ].where((e) => e.isNotEmpty).join(' · ');
  }

  List<_Blk> get _blocks {
    final t = _t;
    if (t == null) return const [];
    return [
      for (final s in t.segments)
        if (s.text.trim().isNotEmpty) _Blk(s.start, s.text.trim()),
    ];
  }

  /// "[07:24]", or null when timestamps are turned off.
  String? _label(_Blk b) => _timestamps ? '[${_clock(b.start)}]' : null;

  /// Plain text layout. [limit] = number of blocks (preview).
  String _plain({int? limit}) {
    final b = StringBuffer();
    if (_header) {
      b.writeln(_title);
      if (_metaLine.isNotEmpty) b.writeln(_metaLine);
      b.writeln();
    }
    int n = 0;
    for (final blk in _blocks) {
      if (limit != null && n++ >= limit) break;
      final l = _label(blk);
      if (l != null) b.writeln(l);
      b.writeln(blk.text);
      b.writeln();
    }
    return b.toString().trimRight();
  }

  // Subtitle cues: split on word timings so each cue is short.
  List<_Cue> get _cues {
    final t = _t;
    if (t == null) return const [];
    final out = <_Cue>[];
    for (final s in t.segments) {
      if (s.words.isEmpty) {
        if (s.text.trim().isNotEmpty) {
          out.add(_Cue(s.start, s.end, s.text.trim()));
        }
        continue;
      }
      var buf = StringBuffer();
      double? cs;
      double ce = s.start;
      void flush() {
        final txt = buf.toString().trim();
        if (txt.isNotEmpty) out.add(_Cue(cs ?? s.start, ce, txt));
        buf = StringBuffer();
        cs = null;
      }

      for (final w in s.words) {
        cs ??= w.start;
        buf.write('${w.text} ');
        ce = w.end;
        final len = buf.length;
        final sentenceEnd = RegExp(r'[.!?]$').hasMatch(w.text);
        if (len > 80 || (w.end - cs!) > 7 || (sentenceEnd && len > 35)) {
          flush();
        }
      }
      flush();
    }
    return out;
  }

  String _stamp(double s, String sep) {
    final ms = (s * 1000).round();
    final h = ms ~/ 3600000;
    final m = (ms % 3600000) ~/ 60000;
    final sec = (ms % 60000) ~/ 1000;
    final r = ms % 1000;
    return '${_two(h)}:${_two(m)}:${_two(sec)}$sep${r.toString().padLeft(3, '0')}';
  }

  String _srt({int? limit}) {
    final b = StringBuffer();
    int i = 1;
    for (final c in _cues) {
      if (limit != null && i > limit) break;
      b.writeln(i++);
      b.writeln('${_stamp(c.start, ',')} --> ${_stamp(c.end, ',')}');
      b.writeln(c.text);
      b.writeln();
    }
    return b.toString().trimRight();
  }

  String _vtt({int? limit}) {
    final b = StringBuffer('WEBVTT\n\n');
    int i = 1;
    for (final c in _cues) {
      if (limit != null && i > limit) break;
      i++;
      b.writeln('${_stamp(c.start, '.')} --> ${_stamp(c.end, '.')}');
      b.writeln(c.text);
      b.writeln();
    }
    return b.toString().trimRight();
  }

  String _json() {
    final t = _t!;
    final map = <String, dynamic>{'title': _title, ...t.toJson()};
    return const JsonEncoder.withIndent('  ').convert(map);
  }

  /// Text shown in the preview card.
  String get _preview {
    if (_t == null) return '';
    switch (_format.id) {
      case 'srt':
        return _srt(limit: 4);
      case 'vtt':
        return _vtt(limit: 4);
      case 'json':
        final lines = _json().split('\n');
        return lines.take(14).join('\n') + (lines.length > 14 ? '\n  ...' : '');
      default:
        return _plain(limit: 3);
    }
  }

  // ---------- file builders ----------

  String _xml(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');

  Uint8List _docx() {
    String para(String text,
        {bool bold = false, String? color, int? size, int after = 120}) {
      final rpr = '${bold ? '<w:b/>' : ''}'
          '${color != null ? '<w:color w:val="$color"/>' : ''}'
          '${size != null ? '<w:sz w:val="$size"/>' : ''}';
      return '<w:p><w:pPr><w:spacing w:after="$after"/></w:pPr><w:r>'
          '<w:rPr>$rpr</w:rPr><w:t xml:space="preserve">${_xml(text)}</w:t>'
          '</w:r></w:p>';
    }

    final body = StringBuffer();
    if (_header) {
      body.write(para(_title, bold: true, size: 40, after: 60));
      if (_metaLine.isNotEmpty) {
        body.write(para(_metaLine, color: '888888', size: 20, after: 240));
      }
    }
    for (final blk in _blocks) {
      final l = _label(blk);
      if (l != null) {
        body.write(para(l, bold: true, color: '6B7A45', size: 20, after: 40));
      }
      body.write(para(blk.text, size: 23, after: 220));
    }

    final document = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
        '<w:body>$body<w:sectPr><w:pgSz w:w="11906" w:h="16838"/>'
        '<w:pgMar w:top="1134" w:right="1134" w:bottom="1134" w:left="1134" '
        'w:header="709" w:footer="709" w:gutter="0"/></w:sectPr></w:body></w:document>';

    const contentTypes = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
        '</Types>';

    const rels = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>'
        '</Relationships>';

    final archive = Archive();
    void add(String name, String content) {
      final bytes = utf8.encode(content);
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
    }

    add('[Content_Types].xml', contentTypes);
    add('_rels/.rels', rels);
    add('word/document.xml', document);

    final List<int>? zipped = ZipEncoder().encode(archive);
    return Uint8List.fromList(zipped!);
  }

  /// The built-in PDF font only knows Latin-1, so map common punctuation and
  /// replace anything else.
  String _latin(String s) {
    const map = {
      '\u2018': "'", '\u2019': "'", '\u201C': '"', '\u201D': '"',
      '\u2013': '-', '\u2014': '-', '\u2026': '...', '\u00A0': ' ',
      '\u2022': '-', '\u00D7': 'x',
    };
    final b = StringBuffer();
    for (final r in s.runes) {
      final ch = String.fromCharCode(r);
      if (map.containsKey(ch)) {
        b.write(map[ch]);
      } else if (r <= 0xFF && (r >= 0x20 || r == 0x0A)) {
        b.write(ch);
      } else {
        b.write('?');
      }
    }
    return b.toString();
  }

  Future<Uint8List> _pdf() async {
    final doc = pw.Document(title: _latin(_title));
    final items = <pw.Widget>[];
    if (_header) {
      items.add(pw.Text(_latin(_title),
          style: pw.TextStyle(fontSize: 22, fontWeight: pw.FontWeight.bold)));
      if (_metaLine.isNotEmpty) {
        items.add(pw.SizedBox(height: 4));
        items.add(pw.Text(_latin(_metaLine),
            style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700)));
      }
      items.add(pw.SizedBox(height: 18));
    }
    for (final blk in _blocks) {
      final l = _label(blk);
      items.add(pw.Padding(
        padding: const pw.EdgeInsets.only(bottom: 12),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            if (l != null)
              pw.Padding(
                padding: const pw.EdgeInsets.only(bottom: 3),
                child: pw.Text(_latin(l),
                    style: pw.TextStyle(
                        fontSize: 9,
                        fontWeight: pw.FontWeight.bold,
                        color: PdfColors.grey700)),
              ),
            pw.Text(_latin(blk.text),
                style: const pw.TextStyle(fontSize: 11.5, lineSpacing: 3)),
          ],
        ),
      ));
    }
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(44),
      build: (_) => items,
    ));
    return doc.save();
  }

  Future<Uint8List> _bytes() async {
    switch (_format.id) {
      case 'pdf':
        return _pdf();
      case 'docx':
        return _docx();
      case 'srt':
        return Uint8List.fromList(utf8.encode(_srt()));
      case 'vtt':
        return Uint8List.fromList(utf8.encode(_vtt()));
      case 'json':
        return Uint8List.fromList(utf8.encode(_json()));
      default:
        return Uint8List.fromList(utf8.encode(_plain()));
    }
  }

  String get _fileName {
    var base = _title.replaceAll(RegExp(r'[^A-Za-z0-9 _\-]'), '_').trim();
    if (base.isEmpty) base = 'transcript';
    if (base.length > 60) base = base.substring(0, 60);
    return '$base.${_format.id}';
  }

  // ---------- actions ----------

  Future<void> _export() async {
    if (_phase != _Phase.idle || _t == null) return;
    if (_blocks.isEmpty) {
      setState(() => _notice = 'This transcript has no text to export.');
      return;
    }
    setState(() {
      _phase = _Phase.working;
      _notice = null;
    });
    try {
      final bytes = await _bytes();
      final dir = await getTemporaryDirectory();
      final path = '${dir.path}/$_fileName';
      await File(path).writeAsBytes(bytes, flush: true);
      if (!mounted) return;

      Rect? origin;
      final box = context.findRenderObject();
      if (box is RenderBox && box.hasSize) {
        origin = box.localToGlobal(Offset.zero) & box.size;
      }
      final result = await SharePlus.instance.share(ShareParams(
        files: [XFile(path, mimeType: _format.mime)],
        subject: _title,
        sharePositionOrigin: origin,
      ));
      if (!mounted) return;

      if (result.status == ShareResultStatus.dismissed) {
        setState(() => _phase = _Phase.idle);
        return;
      }
      setState(() => _phase = _Phase.done);
      _pop.forward(from: 0);
      _resetT?.cancel();
      _resetT = Timer(const Duration(milliseconds: 2200), () {
        if (mounted) setState(() => _phase = _Phase.idle);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _phase = _Phase.idle;
        _notice = 'Export failed: $e';
      });
    }
  }

  Future<void> _copyText() async {
    if (_t == null) return;
    await Clipboard.setData(ClipboardData(text: _plain()));
    if (!mounted) return;
    setState(() => _copied = true);
    _copyT?.cancel();
    _copyT = Timer(const Duration(milliseconds: 1800), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  // ---------- helpers ----------

  double _p(double start, double end, [Curve curve = Curves.easeOutCubic]) =>
      curve.transform(((_intro.value - start) / (end - start)).clamp(0.0, 1.0));

  Widget _enter(double start, Widget child) {
    final p = _p(start, start + 0.35);
    return Opacity(
      opacity: p,
      child: Transform.translate(offset: Offset(0, (1 - p) * 22), child: child),
    );
  }

  // ---------- build ----------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _C.bg,
      body: SafeArea(
        child: AnimatedBuilder(
          animation: Listenable.merge([_intro, _pop]),
          builder: (context, _) {
            return Column(
              children: [
                _enter(0, _topBar()),
                Expanded(child: _body()),
                if (_t != null) _enter(0.4, _bottomBar()),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _topBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 6),
      child: Row(
        children: [
          _Pressable(
            onTap: () => Navigator.maybePop(context),
            child: Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: _C.card,
                shape: BoxShape.circle,
                border: Border.all(color: _C.divider),
              ),
              child: const Icon(Icons.arrow_back_ios_new,
                  size: 18, color: _C.text),
            ),
          ),
        ],
      ),
    );
  }

  Widget _body() {
    if (_loading) {
      return const Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2, color: _C.accent),
        ),
      );
    }
    if (_job == null) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: 32),
          child: Text(
            'No finished transcripts yet.\nRecord or import a file, then come back to export it.',
            textAlign: TextAlign.center,
            style: TextStyle(color: _C.textSecondary, height: 1.4),
          ),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
      physics: const BouncingScrollPhysics(),
      children: [
        _enter(
          0.04,
          const Text(
            'Export',
            style: TextStyle(
              fontFamily: 'Newsreader',
              fontFamilyFallback: ['Georgia', 'serif'],
              fontSize: 34,
              height: 1.1,
              letterSpacing: -0.3,
              color: _C.text,
            ),
          ),
        ),
        const SizedBox(height: 16),
        _enter(0.08, _selectedCard()),
        const SizedBox(height: 22),
        _enter(0.14, _sectionTitle('Format')),
        const SizedBox(height: 10),
        _enter(0.18, _formatGrid()),
        AnimatedSize(
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: (_isSub || _isJson)
              ? Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: _infoNote(_isSub
                      ? 'Subtitle files are cut into short timed lines from the word timings. The options below do not apply.'
                      : 'JSON keeps everything: segments, words and their timings.'),
                )
              : const SizedBox(width: double.infinity),
        ),
        const SizedBox(height: 22),
        _enter(0.24, _sectionTitle('Options')),
        const SizedBox(height: 10),
        _enter(0.28, _optionsCard()),
        const SizedBox(height: 22),
        _enter(0.34, _sectionTitle('Preview')),
        const SizedBox(height: 10),
        _enter(0.38, _previewCard()),
        if (_notice != null || _error != null) ...[
          const SizedBox(height: 14),
          _noticeCard(_notice ?? _error!),
        ],
      ],
    );
  }

  Widget _sectionTitle(String t) => Text(
        t,
        style: const TextStyle(
          fontFamily: 'Newsreader',
          fontFamilyFallback: ['Georgia', 'serif'],
          fontSize: 21,
          color: _C.text,
        ),
      );

  Widget _selectedCard() {
    final canChange = _queue.completed.length > 1;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _C.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _C.divider),
      ),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: _C.secondaryBg,
              borderRadius: BorderRadius.circular(14),
            ),
            child:
                const Icon(Icons.description_outlined, size: 20, color: _C.accent),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontWeight: FontWeight.w500, color: _C.text)),
                const SizedBox(height: 2),
                Text(_metaLine,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: _C.muted)),
              ],
            ),
          ),
          if (canChange)
            _Pressable(
              onTap: _change,
              child: Container(
                height: 40,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: _C.divider),
                ),
                child: const Text('Change',
                    style: TextStyle(fontSize: 13, color: _C.textSecondary)),
              ),
            ),
        ],
      ),
    );
  }

  Widget _formatGrid() {
    return LayoutBuilder(builder: (context, c) {
      const gap = 10.0;
      final w = (c.maxWidth - gap * 2) / 3;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: List.generate(_formats.length, (i) {
          final f = _formats[i];
          final on = f.id == _format.id;
          final p = _p(0.18 + i * 0.03, 0.5 + i * 0.03, Curves.easeOutBack);
          return Transform.scale(
            scale: p.clamp(0.0, 1.05),
            child: _Pressable(
              onTap: () => setState(() {
                _format = f;
                _notice = null;
              }),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 250),
                width: w,
                height: 74,
                decoration: BoxDecoration(
                  color: on ? _C.accent.withOpacity(0.12) : _C.card,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                      color: on ? _C.accent : _C.divider,
                      width: on ? 1.5 : 1),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(f.label,
                        style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: on ? _C.accent : _C.text)),
                    const SizedBox(height: 2),
                    Text(f.sub,
                        style:
                            const TextStyle(fontSize: 11, color: _C.muted)),
                  ],
                ),
              ),
            ),
          );
        }),
      );
    });
  }

  Widget _infoNote(String text) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _C.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _C.divider),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.info_outline, size: 16, color: _C.textSecondary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(text,
                style: const TextStyle(
                    fontSize: 12, color: _C.textSecondary, height: 1.4)),
          ),
        ],
      ),
    );
  }

  Widget _optionsCard() {
    final textOpts = !_isSub && !_isJson;
    Widget row(String title, String sub, bool value, ValueChanged<bool> on,
        {bool enabled = true}) {
      return AnimatedOpacity(
        duration: const Duration(milliseconds: 200),
        opacity: enabled ? 1 : 0.4,
        child: IgnorePointer(
          ignoring: !enabled,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: const TextStyle(color: _C.text)),
                      Text(sub,
                          style:
                              const TextStyle(fontSize: 12, color: _C.muted)),
                    ],
                  ),
                ),
                _Switch(value: value, label: title, onChanged: on),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      decoration: BoxDecoration(
        color: _C.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _C.divider),
      ),
      child: Column(
        children: [
          row('Include timestamps', 'Show [mm:ss] before each block',
              _timestamps, (v) => setState(() => _timestamps = v),
              enabled: textOpts),
          const Divider(color: _C.divider, height: 1),
          row('Include title and details', 'Title, date and language on top',
              _header, (v) => setState(() => _header = v),
              enabled: textOpts),
        ],
      ),
    );
  }

  Widget _previewCard() {
    final mono = _isSub || _isJson;
    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(maxHeight: 260),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _C.secondaryBg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _C.divider),
      ),
      child: ClipRect(
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 220),
          child: Text(
            _preview,
            key: ValueKey('${_format.id}$_timestamps$_header${_job?.id}'),
            overflow: TextOverflow.fade,
            style: TextStyle(
              fontFamily: mono ? 'monospace' : null,
              fontSize: mono ? 12 : 14,
              height: 1.55,
              color: _C.textSecondary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _noticeCard(String text) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _C.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _C.error),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.warning_amber_rounded, size: 18, color: _C.error),
          const SizedBox(width: 10),
          Expanded(
            child: Text(text,
                style: const TextStyle(fontSize: 13, color: _C.error)),
          ),
        ],
      ),
    );
  }

  Widget _bottomBar() {
    final working = _phase == _Phase.working;
    final done = _phase == _Phase.done;
    final pop = 1 + 0.2 * (1 - (_pop.value - 0.5).abs() * 2).clamp(0.0, 1.0);

    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      decoration: const BoxDecoration(
        color: _C.bg,
        border: Border(top: BorderSide(color: _C.divider)),
      ),
      child: Row(
        children: [
          _Pressable(
            onTap: _copyText,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 250),
              width: 54,
              height: 54,
              decoration: BoxDecoration(
                color: _copied ? _C.accent.withOpacity(0.14) : _C.card,
                shape: BoxShape.circle,
                border:
                    Border.all(color: _copied ? _C.accent2 : _C.divider),
              ),
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                transitionBuilder: (c, a) =>
                    ScaleTransition(scale: a, child: c),
                child: Icon(
                  _copied ? Icons.check : Icons.copy_rounded,
                  key: ValueKey(_copied),
                  size: 20,
                  color: _copied ? _C.accent : _C.textSecondary,
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: _Pressable(
              onTap: _export,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 250),
                height: 54,
                padding: const EdgeInsets.symmetric(horizontal: 22),
                decoration: BoxDecoration(
                  color: done ? _C.accent : _C.text,
                  borderRadius: BorderRadius.circular(27),
                ),
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  transitionBuilder: (c, a) => ScaleTransition(
                    scale: a,
                    child: FadeTransition(opacity: a, child: c),
                  ),
                  child: working
                      ? const Center(
                          key: ValueKey('w'),
                          child: SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(
                                strokeWidth: 2.4, color: _C.bg),
                          ),
                        )
                      : done
                          ? Center(
                              key: const ValueKey('d'),
                              child: Transform.scale(
                                scale: pop,
                                child: const Icon(Icons.check,
                                    size: 24, color: _C.bg),
                              ),
                            )
                          : Row(
                              key: ValueKey(_format.id),
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  'Export as ${_format.label}',
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: _C.bg,
                                  ),
                                ),
                                const Icon(Icons.ios_share,
                                    size: 20, color: _C.bg),
                              ],
                            ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------- widgets ----------

class _Pressable extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;
  const _Pressable({required this.child, required this.onTap});

  @override
  State<_Pressable> createState() => _PressableState();
}

class _PressableState extends State<_Pressable> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _down = true),
      onTapCancel: () => setState(() => _down = false),
      onTapUp: (_) => setState(() => _down = false),
      onTap: widget.onTap,
      child: AnimatedScale(
        scale: _down ? 0.96 : 1,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: widget.child,
      ),
    );
  }
}

class _Switch extends StatelessWidget {
  final bool value;
  final String label;
  final ValueChanged<bool> onChanged;
  const _Switch({
    required this.value,
    required this.label,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      toggled: value,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onChanged(!value),
        child: SizedBox(
          width: 56,
          height: 44,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              width: 46,
              height: 28,
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: value ? _C.accent : _C.divider,
                borderRadius: BorderRadius.circular(14),
              ),
              child: AnimatedAlign(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                alignment:
                    value ? Alignment.centerRight : Alignment.centerLeft,
                child: Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color: value ? _C.bg : _C.text,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}