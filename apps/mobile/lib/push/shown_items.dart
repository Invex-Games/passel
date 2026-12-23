import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

/// The background isolate's word to the main one, for an app that comes to the front while a push is
/// being handled: which isolate handles a push is settled when it arrives, and showing its
/// notification takes a moment more.
///
/// Both isolates run in one process, whose isolates find each other's ports by name. Only a word is
/// passed, and the main isolate decides what it means: a flag it left there would stay behind if it
/// ended without taking it back, and hold back every notification after that.
const _portName = 'link.passel.app/shown-items';

/// Tells the main isolate, if there is one, that the notification of the item [itemId] is shown.
void tellShown(String itemId) =>
    IsolateNameServer.lookupPortByName(_portName)?.send(itemId);

/// The items whose notifications are shown from now on, by id, for the main isolate to listen to.
Stream<String> shownItems() {
  final port = ReceivePort();

  // An earlier main isolate, which ended with its activity, leaves its port's name behind
  IsolateNameServer.removePortNameMapping(_portName);
  IsolateNameServer.registerPortWithName(port.sendPort, _portName);

  return port.cast<String>();
}
