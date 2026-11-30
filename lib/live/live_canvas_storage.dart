import 'package:pdf_document/pdf_document.dart' show PdfDocument;

import '../data/ink.dart';
import '../data/notebook.dart';
import '../data/paper.dart';
import 'live_canvas.dart';

Future<Notebook> saveLiveCanvas(
  LocalNotebookRepository repository,
  LiveCanvasModel canvas, {
  required DateTime now,
  required String date,
  Notebook? existing,
}) async {
  final drawing = canvas.ink.snapshot();
  final bytes = await createPaper('blank');
  final page = inkPageId(PdfDocument.open(bytes), 0);
  return repository.saveWithInk(
    existing ??
        Notebook(
          id: LocalNotebookRepository.newId(),
          title: 'Live Canvas · $date',
          paper: 'blank',
          created: now,
          modified: now,
        ),
    bytes,
    canvas.documentForPage(page, drawing: drawing),
  );
}
