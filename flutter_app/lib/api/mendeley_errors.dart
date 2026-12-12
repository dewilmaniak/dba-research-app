/// Problems talking to Mendeley, with messages meant for the person using the app.
class MendeleyException implements Exception {
  const MendeleyException(this.message, {this.status});
  final String message;

  /// The HTTP status Mendeley answered with, if it answered.
  final int? status;
  @override
  String toString() => message;
}

class NotSignedIn extends MendeleyException {
  const NotSignedIn([super.message = 'Please sign in to Mendeley.']);
}

class NotConfigured extends MendeleyException {
  const NotConfigured([super.message = 'Enter your Mendeley app ID and secret in Settings first.']);
}

class Offline extends MendeleyException {
  const Offline([super.message = 'Could not reach Mendeley. Are you online?']);
}
