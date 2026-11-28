import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../core/client.dart';
import '../core/discovery.dart';
import '../core/identity.dart';
import '../core/notifier.dart';
import '../core/peers.dart';
import '../core/protocol.dart';
import '../core/server.dart';
import '../core/transfer.dart';
import '../core/trust.dart';
import '../platform/platform.dart';
import 'history.dart';
import 'settings.dart';

/// Händelser som gränssnittet kan vilja visa.
sealed class AppEvent {}

class TextReceivedEvent extends AppEvent {
  TextReceivedEvent(this.text, this.from, {required this.copied});
  final String text;
  final String from;
  final bool copied;
}

class TransferFinishedEvent extends AppEvent {
  TransferFinishedEvent(this.transfer);
  final Transfer transfer;
}

class OfferEvent extends AppEvent {
  OfferEvent(this.offer);
  final IncomingOffer offer;
}

/// Håller ihop hela appen: identitet, nätverk, överföringar och historik.
class AppController extends Notifier implements ServerDelegate {
  AppController({required this.platform, this.receive = true});

  final AppPlatform platform;

  /// Ska den här instansen kunna ta emot filer? (Delningsarket på Android
  /// skickar bara.)
  final bool receive;

  late final Identity identity;
  late final TrustStore trust;
  late final HistoryStore history;
  late final AppSettings settings;
  late final Discovery discovery;
  late final PeerRegistry peers;
  late final ShareClient client;
  ShareServer? _server;
  late ReceiveSink _sink;
  late Directory _dataDir;

  int _port = kDefaultServerPort;
  bool _ready = false;
  bool get ready => _ready;
  bool get receiving => _server?.isRunning ?? false;

  /// Pågående överföringar.
  final List<Transfer> active = [];

  /// Förfrågningar som väntar på svar från användaren.
  final List<IncomingOffer> offers = [];

  final _events = StreamController<AppEvent>.broadcast();
  Stream<AppEvent> get events => _events.stream;

  Future<void> init() async {
    _dataDir = await platform.dataDirectory();
    await _dataDir.create(recursive: true);
    final sep = Platform.pathSeparator;
    settings = AppSettings(File('${_dataDir.path}${sep}settings.json'));
    await settings.load();
    identity = await Identity.loadOrCreate(
      _dataDir,
      defaultName: await platform.defaultDeviceName(),
    );
    trust = TrustStore(File('${_dataDir.path}${sep}trusted.json'));
    await trust.load();
    history = HistoryStore(File('${_dataDir.path}${sep}history.json'));
    await history.load();
    _sink = platform.receiveSink(settings);

    client = ShareClient(selfInfo: () => selfInfo, trust: trust);
    discovery = Discovery(selfInfo: () => selfInfo, passive: !receive);
    peers = PeerRegistry(trust: trust, discovery: discovery, selfId: identity.id);
    peers.addListener(notifyListeners);
    trust.addListener(notifyListeners);
    history.addListener(notifyListeners);
    settings.addListener(notifyListeners);

    await start();
    _ready = true;
    notifyListeners();
  }

  /// Startar nätverket (anropas också när appen kommer tillbaka i förgrunden).
  Future<void> start() async {
    await platform.acquireNetwork();
    if (receive && _server == null) {
      final server = ShareServer(identity: identity, trust: trust, delegate: this);
      try {
        _port = await server.start();
        _server = server;
      } catch (_) {
        // Kunde inte starta mottagningen; vi kan fortfarande skicka.
      }
    }
    if (!discovery.isRunning) {
      await discovery.start();
    } else {
      discovery.announce(query: true);
    }
    peers.start();
    unawaited(peers.refresh(allowScan: true));
    notifyListeners();
  }

  /// Stänger av nätverket (t.ex. när Android-appen stängs).
  Future<void> stop() async {
    peers.stop();
    await discovery.stop(sayBye: receive);
    await _server?.stop();
    _server = null;
    await platform.releaseNetwork();
    notifyListeners();
  }

  @override
  DeviceInfo get selfInfo =>
      identity.info(platform: platform.kind, port: _port);

  Future<void> rename(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed == identity.name) return;
    identity.name = trimmed.length > 40 ? trimmed.substring(0, 40) : trimmed;
    await identity.saveTo(_dataDir);
    discovery.announce();
    notifyListeners();
  }

  Future<void> forget(String peerId) => trust.remove(peerId);

  // ------------------------------------------------------------- Skicka --

  /// Skickar filer och/eller text till en enhet.
  Transfer? send(
    PeerView peer, {
    List<OutgoingFile> files = const [],
    List<String> texts = const [],
  }) {
    final info = peer.info;
    final address = peer.address;
    if (info == null || address == null) return null;
    if (files.isEmpty && texts.isEmpty) return null;
    final transfer = client.send(
      target: info,
      address: address,
      files: files,
      texts: texts.map(OutgoingText.new).toList(),
    );
    _track(transfer);
    return transfer;
  }

  void _track(Transfer transfer) {
    active.insert(0, transfer);
    transfer.addListener(notifyListeners);
    notifyListeners();
    transfer.done.then((_) async {
      transfer.removeListener(notifyListeners);
      active.remove(transfer);
      // Nekade/avbrutna förfrågningar som aldrig började sparas inte.
      final worthKeeping = transfer.status == TransferStatus.done ||
          transfer.bytesDone > 0 ||
          transfer.direction == TransferDirection.outgoing;
      if (worthKeeping) await history.add(transfer);
      _events.add(TransferFinishedEvent(transfer));
      notifyListeners();
    });
  }

  void cancel(Transfer transfer) => transfer.onCancel?.call();

  // ---------------------------------------------------------- Ta emot --

  void respond(IncomingOffer offer, {required bool accept, bool trust = true}) {
    offer.respond(OfferDecision(accept: accept, trust: accept && trust));
    offers.remove(offer);
    notifyListeners();
  }

  @override
  ReceiveSink get sink => _sink;

  @override
  void askUser(IncomingOffer offer) {
    offers.add(offer);
    _events.add(OfferEvent(offer));
    notifyListeners();
  }

  @override
  void offerClosed(IncomingOffer offer) {
    if (offers.remove(offer)) notifyListeners();
  }

  @override
  void peerContacted(DeviceInfo info, String address) {
    peers.see(info, address);
  }

  @override
  void textReceived(Transfer transfer, TransferEntry entry) {
    final text = entry.text ?? '';
    var copied = false;
    if (settings.autoCopyText && text.isNotEmpty) {
      Clipboard.setData(ClipboardData(text: text));
      copied = true;
    }
    _events.add(TextReceivedEvent(text, transfer.peerName, copied: copied));
  }

  @override
  void transferStarted(Transfer transfer) => _track(transfer);

  @override
  void dispose() {
    unawaited(stop());
    super.dispose();
  }
}
