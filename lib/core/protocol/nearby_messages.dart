/// Messages between two phones over Nearby, as BYTES payloads in JSON.
/// The sender offers the whole batch; the receiver answers with one token per
/// accepted file; each FILE payload is then announced with its token.
class NearbyMessage {
  NearbyMessage._();

  /// {type, id, version, name, files: [{name, size}]}
  static const offer = 'offer';

  /// {type, id, accepted, tokens?, error?}: the id of the offer it answers
  static const answer = 'answer';

  /// {type, token, payload_id}
  static const file = 'file';

  /// {type}: the sender ends its batch here; the rest of it will not come.
  static const stop = 'stop';

  /// Why an offer was not asked about: another question was up.
  static const busy = 'busy';
}
