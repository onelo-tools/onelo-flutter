import 'client.dart';
import 'marketing_consent.dart';
import 'types.dart';

class OneloWaitlist {
  final OneloClient _client;

  const OneloWaitlist(this._client);

  /// Join a waitlist. [consent] (#818): the checkboxes your form showed —
  /// Marketing Consent and the waitlist's custom checkbox. [language] (#1038):
  /// the App's language for this sign-up; omitted, the device language is sent
  /// and the backend stores the join's Page Language for the waitlist emails.
  Future<WaitlistResult> join(
    String slug, {
    required String email,
    OneloWaitlistConsent? consent,
    String? language,
  }) =>
      _client.joinWaitlist(slug, email, consent: consent, language: language);
}
