import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noter/data/ink.dart';
import 'package:noter/data/notebook.dart';
import 'package:noter/live/live_canvas.dart';
import 'package:noter/live/live_canvas_storage.dart';
import 'package:noter/live/live_host_page.dart';
import 'package:noter/live/live_viewer_page.dart';
import 'package:noter/sync/sync_controller.dart';
import 'package:noter/live/live_channel.dart';
import 'package:noter/sync/sync_crypto.dart';
import 'package:noter/ui/ink_layer.dart';
import 'package:noter/ui/selection_transform_overlay.dart';
import 'package:pdf/pdf.dart' show PdfPageFormat;
import 'package:pdf_document/pdf_document.dart' show PdfDocument;

void main() {
  test('Live Canvas keeps rotated and oversized scaled ink within A4', () {
    final stroke = InkStroke(
      id: 'corner',
      page: LiveCanvasModel.page,
      order: 0,
      color: 0xff123456,
      width: 15,
      points: Float32List.fromList([5, 10, .5, 70, 90, .5]),
    );
    final boundary = Rect.fromLTWH(
      0,
      0,
      PdfPageFormat.a4.width,
      PdfPageFormat.a4.height,
    );
    for (final transform in const [
      SelectionTransform(origin: Offset(8, 8), delta: Offset(-300, -300)),
      SelectionTransform(origin: Offset(8, 8), rotation: pi / 4),
      SelectionTransform(origin: Offset(8, 8), scaleX: 18, scaleY: 20),
    ]) {
      final bounded = constrainLiveSelection(transform, [stroke]);
      final moved = stroke.transform(
        origin: bounded.origin,
        scaleX: bounded.scaleX,
        scaleY: bounded.scaleY,
        rotation: bounded.rotation,
        delta: bounded.delta,
      );
      expect(boundary.contains(moved.bounds.topLeft), isTrue);
      expect(boundary.contains(moved.bounds.bottomRight), isTrue);
    }
  });

  test(
    'Live Channel preserves an HTTP 404 and opens a valid upgraded socket',
    () => HttpOverrides.runWithHttpOverrides(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        if (request.uri.path.endsWith('/active')) {
          final socket = await WebSocketTransformer.upgrade(request);
          socket.listen((_) => socket.add('joined'));
        } else {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
        }
      });
      final address = Uri.parse('http://127.0.0.1:${server.port}');
      final crypto = await SyncCrypto.create(
        await SyncCrypto.generateRecoveryKey(),
        'room',
      );
      await expectLater(
        LiveChannel(address, 'expired', crypto).join('account-viewer', 'token'),
        throwsA(
          isA<WebSocketException>().having(
            (error) => error.httpStatusCode,
            'HTTP code',
            404,
          ),
        ),
      );
      final channel = await LiveChannel(
        address,
        'active',
        crypto,
      ).join('account-viewer', 'token');
      expect(await channel.stream.first, 'joined');
      await channel.sink.close();
    }, _RealHttp()),
  );

  testWidgets('laser packets are ephemeral and use the existing points event', (
    tester,
  ) async {
    final host = LiveCanvasModel();
    final viewer = LiveCanvasModel();
    final events = <Map<String, Object>>[];
    host.onEvent = (event) {
      events.add(event);
      viewer.receive(event);
    };
    host.pointLaser(const Offset(20, 30));
    expect(viewer.laser.value, const Offset(20, 30));
    host.pointLaser(const Offset(25, 35));
    await tester.pump(const Duration(milliseconds: 33));
    expect(viewer.laser.value, const Offset(25, 35));
    expect(
      events.every(
        (event) =>
            event['type'] == 'points' && (event['points'] as List).isEmpty,
      ),
      isTrue,
    );
    expect(host.canUndo, isFalse);
    expect(host.snapshot().containsKey('laser'), isFalse);
    expect(host.documentForPage('2:0').strokes, isEmpty);
    await tester.pump(const Duration(milliseconds: 600));
    expect(viewer.laser.value, isNull);
    host.pointLaser(const Offset(12, 18));
    host.pointLaser(null);
    expect(viewer.laser.value, isNull);
    host.dispose();
    viewer.dispose();
  });

  test(
    'saving a viewer snapshot creates editable ink and preserves its notebook',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'noter-live-snapshot-',
      );
      final repository = LocalNotebookRepository(directory);
      final viewer = LiveCanvasModel();
      addTearDown(() async {
        viewer.dispose();
        await repository.flush();
        await directory.delete(recursive: true);
      });
      final now = DateTime.utc(2026, 11, 30);
      viewer.begin(0xff123456, 3, send: false);
      viewer.point(100, 150, .4, send: false);
      viewer.point(120, 160, .6, send: false);
      viewer.finish();
      viewer.pointLaser(const Offset(20, 30), send: false);
      final saved = await saveLiveCanvas(
        repository,
        viewer,
        now: now,
        date: '30.11.2026',
      );
      final (document, _, _) = await repository.openInk(saved.id);
      expect(document.strokes.single.points.take(2), [100, 150]);
      expect(
        document.strokes.single.page,
        inkPageId(PdfDocument.open(await repository.load(saved.id)), 0),
      );
      final updated = await saveLiveCanvas(
        repository,
        viewer,
        now: now,
        date: '30.11.2026',
        existing: saved,
      );
      expect(updated.id, saved.id);
      expect(await repository.list(), hasLength(1));
    },
  );

  testWidgets(
    'a missing broadcast stops reconnecting and allows manual retry',
    (tester) async {
      final channel = await tester.runAsync(
        () async => _MissingLiveChannel(
          await SyncCrypto.create(
            await SyncCrypto.generateRecoveryKey(),
            'room',
          ),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: LiveViewerPage(
            join: () async => (channel: channel!, token: 'token'),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.text('The Live Canvas broadcast ended or no longer exists.'),
        findsOneWidget,
      );
      expect(channel!.attempts, 1);
      await tester.pump(const Duration(seconds: 90));
      expect(channel.attempts, 1);
      await tester.tap(find.text('Retry'));
      await tester.pump();
      expect(channel.attempts, 2);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('stylus pressure and the momentary eraser work on Live Canvas', (
    tester,
  ) async {
    final root = Directory.systemTemp.createTempSync('notixer-live-stylus-');
    addTearDown(() => root.deleteSync(recursive: true));
    final repository = LocalNotebookRepository(root);
    await tester.runAsync(
      () => repository.catalog.drawingPreferences.setWholeStrokeEraser(true),
    );
    final sync = SyncController(repository);
    addTearDown(sync.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: LiveHostPage(repository: repository, sync: sync),
      ),
    );
    final surface = find.byType(LiveCanvasSurface);
    final model = tester.widget<LiveCanvasSurface>(surface).model;
    final center = tester.getCenter(surface);
    final finger = TestPointer(1, PointerDeviceKind.touch);
    await tester.sendEventToBinding(finger.down(center));
    await tester.sendEventToBinding(finger.up());
    expect(model.ink.index.strokes, isEmpty);

    final pen = TestPointer(2, PointerDeviceKind.stylus);
    await tester.sendEventToBinding(pen.down(center));
    final move = pen.move(center + const Offset(12, 0));
    await tester.sendEventToBinding(
      PointerMoveEvent(
        viewId: move.viewId,
        pointer: move.pointer,
        device: move.device,
        kind: move.kind,
        position: move.position,
        delta: move.delta,
        buttons: move.buttons,
        pressure: .25,
        pressureMin: 0,
        pressureMax: 1,
      ),
    );
    await tester.sendEventToBinding(pen.up());
    final stroke = model.ink.index.strokes.single;
    expect(stroke.points.last, .25);

    await tester.sendEventToBinding(
      pen.down(center, buttons: kPrimaryStylusButton),
    );
    expect(model.ink.hidden, contains(stroke.id));
    await tester.sendEventToBinding(
      pen.move(center + const Offset(12, 0), buttons: kPrimaryButton),
    );
    await tester.sendEventToBinding(pen.up());
    expect(model.ink.index.strokes.single.id, isNot(stroke.id));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'pinch and zoom controls keep ink input aligned and colors separate',
    (tester) async {
      final root = Directory.systemTemp.createTempSync('notixer-live-tools-');
      addTearDown(() => root.deleteSync(recursive: true));
      final repository = LocalNotebookRepository(root);
      final sync = SyncController(repository);
      addTearDown(sync.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: LiveHostPage(repository: repository, sync: sync),
        ),
      );
      final surface = find.byType(LiveCanvasSurface);
      final layer = find.byType(InkLayer);
      final model = tester.widget<LiveCanvasSurface>(surface).model;
      final pen = TestPointer(10, PointerDeviceKind.stylus);
      final center = tester.getCenter(layer);
      final initialWidth = tester.getSize(layer).width;
      await tester.tap(find.byTooltip('Zoom in'));
      await tester.pump();
      expect(tester.getSize(layer).width, greaterThan(initialWidth));

      await tester.tap(find.byTooltip('Pen color'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Royal blue'));
      await tester.pumpAndSettle();
      await tester.sendEventToBinding(pen.down(center));
      await tester.sendEventToBinding(pen.up());
      final stroke = model.ink.index.strokes.single;
      expect(stroke.color, 0xff3572db);
      expect(stroke.points[0], closeTo(PdfPageFormat.a4.width / 2, .1));
      expect(stroke.points[1], closeTo(PdfPageFormat.a4.height / 2, .1));

      await tester.tap(find.byTooltip('Fit page'));
      await tester.pump();
      expect(tester.getSize(layer).width, initialWidth);
      await tester.tap(find.byTooltip('Enable finger drawing'));
      await tester.pump();
      final first = TestPointer(11, PointerDeviceKind.touch);
      final second = TestPointer(12, PointerDeviceKind.touch);
      await tester.sendEventToBinding(first.down(center - const Offset(28, 0)));
      await tester.sendEventToBinding(
        second.down(center + const Offset(28, 0)),
      );
      await tester.sendEventToBinding(
        second.move(center + const Offset(70, 0)),
      );
      await tester.sendEventToBinding(first.up());
      await tester.sendEventToBinding(second.up());
      await tester.pump();
      expect(tester.getSize(layer).width, greaterThan(initialWidth));
      expect(model.ink.index.strokes, hasLength(1));

      await tester.tap(find.byTooltip('Highlighter'));
      await tester.pump();
      await tester.tap(find.byTooltip('Highlighter color'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Green'));
      await tester.pumpAndSettle();
      await tester.sendEventToBinding(pen.down(center));
      await tester.sendEventToBinding(pen.up());
      expect(model.ink.index.strokes.map((ink) => ink.color), [
        0xff3572db,
        0x75238b7e,
      ]);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'pen and marker widths accept decimals and stream independently',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final root = Directory.systemTemp.createTempSync('notixer-live-width-');
      addTearDown(() => root.deleteSync(recursive: true));
      final repository = LocalNotebookRepository(root);
      final sync = SyncController(repository);
      final viewer = LiveCanvasModel();
      addTearDown(sync.dispose);
      addTearDown(viewer.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: LiveHostPage(repository: repository, sync: sync),
        ),
      );
      final surface = find.byType(LiveCanvasSurface);
      final model = tester.widget<LiveCanvasSurface>(surface).model;
      model.onEvent = viewer.receive;
      final pen = TestPointer(10, PointerDeviceKind.stylus);

      Future<void> openWidth(String tool) async {
        await tester.tap(find.byTooltip('$tool width'));
        await tester.pumpAndSettle();
      }

      Future<void> applyWidth(String value) async {
        await tester.enterText(find.byType(TextFormField), value);
        await tester.tap(find.text('Apply'));
        await tester.pumpAndSettle();
      }

      Future<void> draw() async {
        final center = tester.getCenter(find.byType(InkLayer));
        await tester.sendEventToBinding(pen.down(center));
        await tester.sendEventToBinding(pen.up());
        await tester.pump();
      }

      expect(find.text('3 pt'), findsOneWidget);
      await openWidth('Pen');
      await applyWidth('0');
      expect(find.text('Enter a width from 0.5 to 30 pt.'), findsOneWidget);
      await applyWidth('6,5');
      expect(find.text('6.5 pt'), findsOneWidget);
      await tester.tap(find.byTooltip('Zoom in'));
      await tester.pump();
      await draw();

      await tester.tap(find.byTooltip('Highlighter'));
      await tester.pump();
      expect(find.text('15 pt'), findsOneWidget);
      await openWidth('Highlighter');
      await applyWidth('24');
      await draw();

      await tester.tap(find.byTooltip('Pen'));
      await tester.pump();
      expect(find.text('6.5 pt'), findsOneWidget);
      await draw();

      expect(model.ink.index.strokes.map((stroke) => stroke.width), [
        6.5,
        24,
        6.5,
      ]);
      expect(viewer.ink.index.strokes.map((stroke) => stroke.width), [
        6.5,
        24,
        6.5,
      ]);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('the lasso moves, transforms and deletes ink on both devices', (
    tester,
  ) async {
    final root = Directory.systemTemp.createTempSync('notixer-live-lasso-');
    addTearDown(() => root.deleteSync(recursive: true));
    final repository = LocalNotebookRepository(root);
    final sync = SyncController(repository);
    final viewer = LiveCanvasModel();
    addTearDown(sync.dispose);
    addTearDown(viewer.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: LiveHostPage(repository: repository, sync: sync),
      ),
    );
    final model = tester
        .widget<LiveCanvasSurface>(find.byType(LiveCanvasSurface))
        .model;
    model.onEvent = viewer.receive;
    final center = tester.getCenter(find.byType(InkLayer));
    final pen = TestPointer(10, PointerDeviceKind.stylus);
    Future<void> gesture(List<Offset> points) async {
      await tester.sendEventToBinding(pen.down(points.first));
      for (final point in points.skip(1)) {
        await tester.sendEventToBinding(pen.move(point));
      }
      await tester.sendEventToBinding(pen.up());
      await tester.pump();
    }

    await gesture([center, center + const Offset(20, 0)]);
    final original = model.ink.index.strokes.single;
    await tester.tap(find.byTooltip('Lasso selection'));
    await tester.pump();
    await gesture([
      center - const Offset(20, 20),
      center + const Offset(40, -20),
      center + const Offset(40, 20),
      center + const Offset(-20, 20),
    ]);
    expect(model.ink.selected, [original.id]);
    final moveOrigin =
        tester.getCenter(find.bySemanticsLabel('Move selection')) -
        const Offset(24, 0);
    await gesture([moveOrigin, moveOrigin + const Offset(36, 10)]);
    final moved = model.ink.index.strokes.single;
    expect(moved.points[0], greaterThan(original.points[0]));
    expect(viewer.ink.index.strokes.single.points, moved.points);

    final resize = await tester.startGesture(
      tester.getCenter(
        find.bySemanticsLabel('Resize selection from right edge'),
      ),
    );
    await resize.moveBy(const Offset(56, 0));
    await tester.pump();
    expect(model.ink.preview.strokes.single.width, greaterThan(moved.width));
    expect(viewer.ink.index.strokes.single.points, moved.points);
    await resize.up();
    await tester.pump();
    final scaled = model.ink.index.strokes.single;
    expect(
      scaled.points[3] - scaled.points[0],
      greaterThan(moved.points[3] - moved.points[0]),
    );
    expect(scaled.points[1], closeTo(moved.points[1], .001));
    expect(viewer.ink.index.strokes.single.points, scaled.points);

    final overlayFinder = find.byType(SelectionTransformOverlay);
    final overlay = tester.widget<SelectionTransformOverlay>(overlayFinder);
    final pivot =
        tester.getTopLeft(overlayFinder) +
        overlay.toLocal(overlay.bounds.center);
    final rotationHandle = tester.getCenter(
      find.bySemanticsLabel('Rotate selection'),
    );
    final from = rotationHandle - pivot;
    final rotate = await tester.startGesture(
      rotationHandle,
      kind: PointerDeviceKind.stylus,
    );
    await rotate.moveTo(pivot + Offset(-from.dy, from.dx));
    await rotate.up();
    await tester.pump();
    final rotated = model.ink.index.strokes.single;
    expect(rotated.points[3] - rotated.points[0], closeTo(0, .01));
    expect(
      (rotated.points[4] - rotated.points[1]).abs(),
      closeTo(scaled.points[3] - scaled.points[0], .01),
    );
    expect(viewer.ink.index.strokes.single.points, rotated.points);

    final cancel = await tester.startGesture(
      tester.getCenter(
        find.bySemanticsLabel('Resize selection from right edge'),
      ),
    );
    await cancel.moveBy(const Offset(56, 0));
    await cancel.cancel();
    await tester.pump();
    expect(model.ink.preview.strokes, isEmpty);
    expect(model.ink.hidden, isEmpty);
    expect(viewer.ink.index.strokes.single.points, rotated.points);

    await tester.tap(find.byTooltip('Delete selection'));
    await tester.pump();
    expect(model.ink.index.strokes, isEmpty);
    expect(viewer.ink.index.strokes, isEmpty);
    for (final expected in [rotated, scaled, moved, original]) {
      await tester.tap(find.byTooltip('Undo'));
      await tester.pump();
      expect(viewer.ink.index.strokes.single.points, expected.points);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'live and finished ink cross chunk boundaries at fractional zoom',
    (tester) async {
      tester.view.devicePixelRatio = 1.25;
      addTearDown(tester.view.resetDevicePixelRatio);
      final model = LiveCanvasModel();
      addTearDown(model.dispose);
      final capture = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: RepaintBoundary(
              key: capture,
              child: SizedBox(
                width: 531,
                height: 359,
                child: LiveCanvasSurface(model: model),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byTooltip('Zoom in'));
      await tester.pump();
      final paper = tester.getRect(find.byType(InkLayer));
      final boundary = tester.getRect(find.byKey(capture));
      final y = ((paper.center.dy - boundary.top) * 1.25).round();
      final left = ((paper.left - boundary.left) * 1.25).ceil() + 15;
      final right = ((paper.right - boundary.left) * 1.25).floor() - 15;
      Future<void> checkStroke() async {
        await tester.pump();
        final render =
            capture.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await render.toImage(pixelRatio: 1.25);
          final bytes = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          final expected = bytes.getUint32((y * image.width + left) * 4);
          expect(expected, isNot(0xffffffff));
          for (var x = left; x <= right; x++) {
            expect(
              bytes.getUint32((y * image.width + x) * 4),
              expected,
              reason: 'The stroke must stay uniform across pixel $x.',
            );
          }
          image.dispose();
        });
      }

      for (final color in [0xff234571, 0x75234571]) {
        model.begin(color, 14);
        for (var i = 0; i <= 144; i++) {
          model.point(
            PdfPageFormat.a4.width * i / 144,
            PdfPageFormat.a4.height / 2,
            .5,
          );
        }
        await checkStroke();
        model.finish();
        await checkStroke();
        model.undo();
        await tester.pump();
      }
      await tester.pumpWidget(const SizedBox());
    },
  );

  test(
    'devices derive the same live key without sharing the vault key',
    () async {
      final recovery = await SyncCrypto.generateRecoveryKey();
      final host = await SyncCrypto.create(recovery, 'account');
      final viewer = await SyncCrypto.create(recovery, 'account');
      final foreign = await SyncCrypto.create(recovery, 'another-account');
      expect(host.liveRoomKey('room'), viewer.liveRoomKey('room'));
      expect(host.liveRoomKey('room'), isNot(foreign.liveRoomKey('room')));
      expect(host.liveRoomKey('room'), isNot(host.liveRoomKey('other-room')));
      expect(host.liveRoomKey('room'), isNot(recovery));
    },
  );

  test('a spectator sees in-flight ink and catches up from a snapshot', () {
    final host = LiveCanvasModel();
    final viewer = LiveCanvasModel();
    final late = LiveCanvasModel();
    addTearDown(host.dispose);
    addTearDown(viewer.dispose);
    addTearDown(late.dispose);
    host.onEvent = viewer.receive;
    host.begin(0xff1d3b50, 3);
    host.point(10, 20, 0.2);
    host.point(20, 30, 0.8);
    host.flush();
    expect(viewer.live.active, isTrue);
    expect(viewer.ink.index.strokes, isEmpty);
    expect(viewer.live.tail!.pointCount, 2);
    late.receive(host.snapshot());
    expect(late.live.tail!.pointCount, 2);
    host.onEvent = (event) {
      viewer.receive(event);
      late.receive(event);
    };
    host.point(30, 40, 0.8);
    host.finish();
    expect(
      viewer.ink.index.strokes.single.points,
      host.ink.index.strokes.single.points,
    );
    expect(
      late.ink.index.strokes.single.points,
      host.ink.index.strokes.single.points,
    );
    expect(late.live.active, isFalse);
    host.erase(const Offset(20, 30), 3);
    expect(late.ink.index.strokes, isEmpty);
    host.undo();
    expect(viewer.ink.index.strokes.single.pointCount, 3);
    host.redo();
    expect(viewer.ink.index.strokes, isEmpty);
  });

  test(
    'large encrypted recovery snapshots fit bounded frames and keep the public revision',
    () async {
      final host = LiveCanvasModel();
      final viewer = LiveCanvasModel();
      addTearDown(host.dispose);
      addTearDown(viewer.dispose);
      final random = Random(13);
      host.ink.apply(
        InkEdit(
          add: [
            for (var index = 0; index < 10; index++)
              InkStroke(
                id: '$index',
                page: LiveCanvasModel.page,
                order: index,
                color: 0xff263238,
                width: 3,
                points: Float32List.fromList([
                  for (var point = 0; point < 8000; point++) ...[
                    random.nextDouble() * 595,
                    random.nextDouble() * 842,
                    random.nextDouble(),
                  ],
                ]),
              ),
          ],
        ),
      );
      final channel = LiveChannel(
        Uri.parse('https://example.test'),
        'room',
        await SyncCrypto.create(await SyncCrypto.generateRecoveryKey(), 'room'),
      );
      final assembly = LiveSnapshotAssembly();
      Map<String, dynamic>? result;
      var count = 0;
      await for (final frame in channel.encodeSnapshot(
        host.snapshot(),
        19,
        relayRouting: true,
        direct: true,
      )) {
        count++;
        final routed = LiveChannel.routedFrame(
          frame,
          recipients: ['a' * 32, 'b' * 32],
        );
        expect(routed.length, lessThanOrEqualTo(liveFrameLimit));
        expect(result, isNull);
        result = await assembly.accept(await channel.decode(frame));
      }
      expect(count, greaterThan(1));
      expect(result?['seq'], 19);
      viewer.receive(result!);
      for (final stroke in host.ink.index.strokes) {
        expect(viewer.ink.index[stroke.id]!.points, stroke.points);
      }
    },
  );

  test(
    'invalid Live Canvas styles are rejected before changing the drawing',
    () {
      final model = LiveCanvasModel();
      addTearDown(model.dispose);
      model.begin(0xff112233, 3, send: false);
      model.point(10, 10, 1, send: false);
      model.finish();
      final stroke = model.ink.index.strokes.single;
      expect(
        () => model.receive({'type': 'begin', 'color': -1, 'width': 5}),
        throwsFormatException,
      );
      expect(
        () => model.receive({
          'type': 'snapshot',
          'add': [],
          'color': 0xff112233,
          'width': 0,
          'points': [10, 10, 1],
        }),
        throwsFormatException,
      );
      expect(model.ink.index.strokes.single, same(stroke));
      expect(model.live.active, isFalse);
    },
  );

  test(
    'encrypted events authenticate the session and carry a sequence',
    () async {
      final server = Uri.parse('https://example.test');
      final key = await SyncCrypto.generateRecoveryKey();
      final channel = LiveChannel(
        server,
        'room',
        await SyncCrypto.create(key, 'room'),
      );
      final other = LiveChannel(
        server,
        'other',
        await SyncCrypto.create(key, 'other'),
      );
      final frame = await channel.encode({'type': 'cancel'}, 42);
      expect(await channel.decode(frame), {
        'type': 'cancel',
        'v': 1,
        'seq': 42,
      });
      await expectLater(other.decode(frame), throwsA(isA<Exception>()));
    },
  );
}

class _MissingLiveChannel extends LiveChannel {
  _MissingLiveChannel(SyncCrypto crypto)
    : super(Uri.parse('https://example.test'), 'room', crypto);

  int attempts = 0;

  @override
  Future<Never> join(
    String role,
    String token, {
    bool relayRouting = false,
  }) async {
    attempts++;
    throw const WebSocketException('Unavailable', HttpStatus.notFound);
  }
}

class _RealHttp extends HttpOverrides {}
