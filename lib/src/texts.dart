import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'customer_portal.dart';
import 'marketing_consent.dart';
import 'store.dart';

/// #1077 — the language this SDK's own texts are drawn in: the App's **Page
/// Language** (ADR-0043). The order is the language the App passes
/// (`Onelo(language: …)`) when it is one of the App Languages, else the device
/// language when it is one, else the App's default — the same language as the
/// Hosted Pages.
///
/// The SDK never chooses it. `/api/sdk/config` is asked with the App's language
/// (or the device language) plus the device locales as `Accept-Language`, and
/// answers `page_language`, chosen in Python (`app.lib.page_language`). The SDK
/// adopts that answer, keeps it for the next launch's first paint, and renders.
/// Until a first answer arrives (and with nothing kept from an earlier launch)
/// the texts are English: the language every App starts with. A backend that
/// omits the field (or answers `null`) leaves the language as it was.
///
/// One value per process: an exception's message has no SDK instance to ask.
/// An app that builds two `Onelo` instances gets the latest answer. Parity with
/// Swift `OneloPageLanguage` (#1074) and Android (#1075).
class OneloPageLanguage {
  OneloPageLanguage._();

  /// The languages Onelo translates its own texts into (`SUPPORTED_LANGUAGES`
  /// in `backend/app/lib/app_languages.py`). `pt` is European Portuguese.
  static const List<String> supported = ['en', 'pl', 'de', 'fr', 'es', 'it', 'pt', 'nl'];

  /// Secure-storage key of the last adopted answer (first paint of the next launch).
  static const String storageKey = 'onelo_page_language';

  static String _current = 'en';

  /// The Page Language the texts are drawn in now.
  static String get current => _current;

  /// Adopt the Page Language the backend answered. Tags compare by primary
  /// subtag (`pl-PL` → `pl`). Returns the adopted value; `null` (nothing
  /// changes) when the answer is missing or no language tag.
  static String? adopt(Object? answer) {
    final primary = primarySubtag(answer is String ? answer : null);
    if (primary == null) return null;
    _current = primary;
    return primary;
  }

  /// The primary subtag of a BCP 47 tag, lowercased (`pt-PT` → `pt`); `null`
  /// for anything that is not a language tag.
  static String? primarySubtag(String? tag) {
    if (tag == null) return null;
    final primary = tag.trim().split(RegExp('[-_]')).first.toLowerCase();
    if (primary.length < 2 || primary.length > 3) return null;
    if (!RegExp(r'^[a-z]+$').hasMatch(primary)) return null;
    // `und` is BCP 47 for "no language known".
    if (primary == 'und') return null;
    return primary;
  }

  /// [tags] (most preferred first) as an `Accept-Language` value
  /// (`pl-PL, en;q=0.9, …`): the backend's next choice when the language asked
  /// with (the App's, or the device's first) is not one the App offers.
  static String? acceptLanguage(List<String> tags) {
    final usable = <String>[];
    for (final tag in tags) {
      if (primarySubtag(tag) != null && !usable.contains(tag)) usable.add(tag);
      if (usable.length == 6) break;
    }
    if (usable.isEmpty) return null;
    return [
      for (var i = 0; i < usable.length; i++)
        i == 0 ? usable[i] : '${usable[i]};q=${math.max(0.1, 1.0 - i * 0.1).toStringAsFixed(1)}',
    ].join(', ');
  }

  /// The device locales, most preferred first; the device language alone when
  /// the platform list is empty.
  static List<String> deviceLanguageTags() {
    List<String> tags;
    try {
      tags = PlatformDispatcher.instance.locales
          .map((l) => l.toLanguageTag())
          .where((t) => t.isNotEmpty && t != 'und')
          .toList();
    } catch (_) {
      tags = const [];
    }
    return tags.isEmpty ? [OneloSignupMarketingConsent.deviceLanguage()] : tags;
  }

  /// Back to the state of a fresh process. Tests only.
  @visibleForTesting
  static void reset() => _current = 'en';
}

/// #1077 — every text this SDK draws itself, in the eight languages Onelo
/// translates into. A developer's own content (app name, plan names, their
/// texts) is never here: it is shown as written. Log lines and messages that
/// address the developer (an invalid key, a missing configuration, raw server
/// diagnostics) stay English. Shared keys use the same words as Swift (#1074)
/// and Android (#1075); the feature badges use the hosted page's words
/// (`frontend/lib/hosted-notice-i18n.ts`).
enum OneloText {
  // Chrome
  close,
  tryAgain,
  signingYouIn,
  // Sign-in retry screen (OneloAuth.initiateError, OneloAuthView)
  couldNotRefreshSignIn,
  couldNotConfirmAccess,
  couldNotStartSignIn,
  signInTemporarilyUnavailable,
  connectionProblem,
  // Load errors of the hosted windows
  couldNotLoadFeedback,
  couldNotLoad,
  somethingWentWrong,
  storeNotConfigured,
  inAppStoreNotAllowed,
  // Feature badges ({plan} is the developer's plan name, as written)
  badgeNew,
  badgeBeta,
  badgeComingSoon,
  badgeAvailableIn,
  badgeUpgrade,
  // Exception messages an App User may be shown
  errorNotAuthenticated,
  errorVerificationRateLimited,
  errorInvalidVerificationToken;

  /// This text in the current Page Language.
  String get text => textIn(OneloPageLanguage.current);

  /// This text in [language]; English when Onelo has no translation for it.
  String textIn(String language) {
    final lang = OneloPageLanguage.primarySubtag(language) ?? 'en';
    return table[lang]?[this] ?? table['en']![this]!;
  }

  /// This text in the current Page Language with each `{name}` filled in.
  String fill(Map<String, String> values) {
    var out = text;
    values.forEach((name, value) => out = out.replaceAll('{$name}', value));
    return out;
  }

  static const Map<String, Map<OneloText, String>> table = {
    'en': {
      OneloText.close: 'Close',
      OneloText.tryAgain: 'Try again',
      OneloText.signingYouIn: 'Signing you in…',
      OneloText.couldNotRefreshSignIn: "Couldn't refresh sign-in. Please try again.",
      OneloText.couldNotConfirmAccess: "Couldn't confirm your access. Please try again.",
      OneloText.couldNotStartSignIn: "Couldn't start sign-in. Please try again.",
      OneloText.signInTemporarilyUnavailable: 'Sign-in is temporarily unavailable. Please try again.',
      OneloText.connectionProblem: 'Connection problem. Check your network and try again.',
      OneloText.couldNotLoadFeedback: "Couldn't load feedback. Please try again.",
      OneloText.couldNotLoad: "Couldn't load. Please check your connection and try again.",
      OneloText.somethingWentWrong: 'Something went wrong. Please try again.',
      OneloText.storeNotConfigured: "The store hasn't been configured yet. Please contact support.",
      OneloText.inAppStoreNotAllowed:
          "Plans can't be purchased inside this app. Buyers purchase on the web and sign in here.",
      OneloText.badgeNew: 'New',
      OneloText.badgeBeta: 'Beta',
      OneloText.badgeComingSoon: 'Coming soon',
      OneloText.badgeAvailableIn: 'Available in {plan}',
      OneloText.badgeUpgrade: 'Change plan',
      OneloText.errorNotAuthenticated: 'User is not authenticated',
      OneloText.errorVerificationRateLimited: 'At most 3 verification emails an hour — try again later',
      OneloText.errorInvalidVerificationToken:
          'This verification link is invalid, already used, replaced by a newer one, or expired',
    },
    'pl': {
      OneloText.close: 'Zamknij',
      OneloText.tryAgain: 'Spróbuj ponownie',
      OneloText.signingYouIn: 'Logowanie…',
      OneloText.couldNotRefreshSignIn: 'Nie udało się odświeżyć logowania. Spróbuj ponownie.',
      OneloText.couldNotConfirmAccess: 'Nie udało się potwierdzić Twojego dostępu. Spróbuj ponownie.',
      OneloText.couldNotStartSignIn: 'Nie udało się rozpocząć logowania. Spróbuj ponownie.',
      OneloText.signInTemporarilyUnavailable: 'Logowanie jest chwilowo niedostępne. Spróbuj ponownie.',
      OneloText.connectionProblem: 'Problem z połączeniem. Sprawdź sieć i spróbuj ponownie.',
      OneloText.couldNotLoadFeedback: 'Nie udało się wczytać formularza opinii. Spróbuj ponownie.',
      OneloText.couldNotLoad: 'Nie udało się wczytać. Sprawdź połączenie i spróbuj ponownie.',
      OneloText.somethingWentWrong: 'Coś poszło nie tak. Spróbuj ponownie.',
      OneloText.storeNotConfigured: 'Sklep nie został jeszcze skonfigurowany. Skontaktuj się z pomocą techniczną.',
      OneloText.inAppStoreNotAllowed:
          'W tej aplikacji nie można kupić planu. Kupujący kupują w przeglądarce i logują się tutaj.',
      OneloText.badgeNew: 'Nowość',
      OneloText.badgeBeta: 'Beta',
      OneloText.badgeComingSoon: 'Wkrótce',
      OneloText.badgeAvailableIn: 'Dostępne w planie {plan}',
      OneloText.badgeUpgrade: 'Zmień plan',
      OneloText.errorNotAuthenticated: 'Użytkownik nie jest zalogowany',
      OneloText.errorVerificationRateLimited: 'Najwyżej 3 e-maile weryfikacyjne na godzinę — spróbuj później',
      OneloText.errorInvalidVerificationToken:
          'Ten link weryfikacyjny jest nieprawidłowy, został już użyty, zastąpiony nowszym albo wygasł',
    },
    'de': {
      OneloText.close: 'Schließen',
      OneloText.tryAgain: 'Erneut versuchen',
      OneloText.signingYouIn: 'Sie werden angemeldet…',
      OneloText.couldNotRefreshSignIn:
          'Die Anmeldung konnte nicht aktualisiert werden. Bitte versuchen Sie es erneut.',
      OneloText.couldNotConfirmAccess: 'Ihr Zugang konnte nicht bestätigt werden. Bitte versuchen Sie es erneut.',
      OneloText.couldNotStartSignIn: 'Die Anmeldung konnte nicht gestartet werden. Bitte versuchen Sie es erneut.',
      OneloText.signInTemporarilyUnavailable:
          'Die Anmeldung ist vorübergehend nicht verfügbar. Bitte versuchen Sie es erneut.',
      OneloText.connectionProblem:
          'Verbindungsproblem. Bitte prüfen Sie Ihr Netzwerk und versuchen Sie es erneut.',
      OneloText.couldNotLoadFeedback: 'Feedback konnte nicht geladen werden. Bitte versuchen Sie es erneut.',
      OneloText.couldNotLoad:
          'Laden nicht möglich. Bitte prüfen Sie Ihre Verbindung und versuchen Sie es erneut.',
      OneloText.somethingWentWrong: 'Etwas ist schiefgelaufen. Bitte versuchen Sie es erneut.',
      OneloText.storeNotConfigured:
          'Der Shop ist noch nicht eingerichtet. Bitte wenden Sie sich an den Support.',
      OneloText.inAppStoreNotAllowed:
          'In dieser App können keine Pläne gekauft werden. Käufer kaufen im Web und melden sich hier an.',
      OneloText.badgeNew: 'Neu',
      OneloText.badgeBeta: 'Beta',
      OneloText.badgeComingSoon: 'Demnächst verfügbar',
      OneloText.badgeAvailableIn: 'Verfügbar im Plan {plan}',
      OneloText.badgeUpgrade: 'Plan ändern',
      OneloText.errorNotAuthenticated: 'Der Benutzer ist nicht angemeldet',
      OneloText.errorVerificationRateLimited:
          'Höchstens 3 Bestätigungs-E-Mails pro Stunde — bitte versuchen Sie es später erneut',
      OneloText.errorInvalidVerificationToken:
          'Dieser Bestätigungslink ist ungültig, wurde bereits verwendet, durch einen neueren ersetzt oder ist abgelaufen',
    },
    'fr': {
      OneloText.close: 'Fermer',
      OneloText.tryAgain: 'Réessayer',
      OneloText.signingYouIn: 'Connexion en cours…',
      OneloText.couldNotRefreshSignIn: 'Impossible d’actualiser la connexion. Veuillez réessayer.',
      OneloText.couldNotConfirmAccess: 'Impossible de confirmer votre accès. Veuillez réessayer.',
      OneloText.couldNotStartSignIn: 'Impossible de démarrer la connexion. Veuillez réessayer.',
      OneloText.signInTemporarilyUnavailable: 'La connexion est temporairement indisponible. Veuillez réessayer.',
      OneloText.connectionProblem: 'Problème de connexion. Vérifiez votre réseau et réessayez.',
      OneloText.couldNotLoadFeedback: 'Impossible de charger le formulaire d’avis. Veuillez réessayer.',
      OneloText.couldNotLoad: 'Chargement impossible. Vérifiez votre connexion et réessayez.',
      OneloText.somethingWentWrong: 'Une erreur s’est produite. Veuillez réessayer.',
      OneloText.storeNotConfigured: 'La boutique n’est pas encore configurée. Veuillez contacter l’assistance.',
      OneloText.inAppStoreNotAllowed:
          'Aucun forfait ne peut être acheté dans cette application. Les acheteurs achètent sur le web et se connectent ici.',
      OneloText.badgeNew: 'Nouveau',
      OneloText.badgeBeta: 'Bêta',
      OneloText.badgeComingSoon: 'Bientôt disponible',
      OneloText.badgeAvailableIn: 'Disponible avec le plan {plan}',
      OneloText.badgeUpgrade: 'Changer de plan',
      OneloText.errorNotAuthenticated: 'L’utilisateur n’est pas connecté',
      OneloText.errorVerificationRateLimited: '3 e-mails de vérification par heure au maximum — réessayez plus tard',
      OneloText.errorInvalidVerificationToken:
          'Ce lien de vérification n’est pas valide, a déjà été utilisé, a été remplacé par un plus récent ou a expiré',
    },
    'es': {
      OneloText.close: 'Cerrar',
      OneloText.tryAgain: 'Reintentar',
      OneloText.signingYouIn: 'Iniciando sesión…',
      OneloText.couldNotRefreshSignIn: 'No hemos podido actualizar el inicio de sesión. Inténtalo de nuevo.',
      OneloText.couldNotConfirmAccess: 'No hemos podido confirmar tu acceso. Inténtalo de nuevo.',
      OneloText.couldNotStartSignIn: 'No hemos podido abrir el inicio de sesión. Inténtalo de nuevo.',
      OneloText.signInTemporarilyUnavailable:
          'El inicio de sesión no está disponible temporalmente. Inténtalo de nuevo.',
      OneloText.connectionProblem: 'Problema de conexión. Comprueba tu red e inténtalo de nuevo.',
      OneloText.couldNotLoadFeedback: 'No se han podido cargar los comentarios. Inténtalo de nuevo.',
      OneloText.couldNotLoad: 'No se ha podido cargar. Comprueba tu conexión e inténtalo de nuevo.',
      OneloText.somethingWentWrong: 'Algo ha salido mal. Inténtalo de nuevo.',
      OneloText.storeNotConfigured: 'La tienda aún no está configurada. Ponte en contacto con el soporte.',
      OneloText.inAppStoreNotAllowed:
          'No se pueden comprar planes dentro de esta aplicación. Los compradores compran en la web e inician sesión aquí.',
      OneloText.badgeNew: 'Nuevo',
      OneloText.badgeBeta: 'Beta',
      OneloText.badgeComingSoon: 'Próximamente',
      OneloText.badgeAvailableIn: 'Disponible en el plan {plan}',
      OneloText.badgeUpgrade: 'Cambiar plan',
      OneloText.errorNotAuthenticated: 'El usuario no ha iniciado sesión',
      OneloText.errorVerificationRateLimited: 'Como máximo 3 correos de verificación por hora — inténtalo más tarde',
      OneloText.errorInvalidVerificationToken:
          'Este enlace de verificación no es válido, ya se ha usado, se ha sustituido por uno más reciente o ha caducado',
    },
    'it': {
      OneloText.close: 'Chiudi',
      OneloText.tryAgain: 'Riprova',
      OneloText.signingYouIn: 'Accesso in corso…',
      OneloText.couldNotRefreshSignIn: 'Non è stato possibile aggiornare l’accesso. Riprova.',
      OneloText.couldNotConfirmAccess: 'Non è stato possibile confermare il tuo accesso. Riprova.',
      OneloText.couldNotStartSignIn: 'Non è stato possibile avviare l’accesso. Riprova.',
      OneloText.signInTemporarilyUnavailable: 'L’accesso è temporaneamente non disponibile. Riprova.',
      OneloText.connectionProblem: 'Problema di connessione. Controlla la rete e riprova.',
      OneloText.couldNotLoadFeedback: 'Impossibile caricare il feedback. Riprova.',
      OneloText.couldNotLoad: 'Impossibile caricare. Controlla la connessione e riprova.',
      OneloText.somethingWentWrong: 'Si è verificato un problema. Riprova.',
      OneloText.storeNotConfigured: 'Lo store non è ancora configurato. Contatta l’assistenza.',
      OneloText.inAppStoreNotAllowed:
          'In questa app non è possibile acquistare piani. Gli acquirenti acquistano sul web e accedono qui.',
      OneloText.badgeNew: 'Novità',
      OneloText.badgeBeta: 'Beta',
      OneloText.badgeComingSoon: 'Prossimamente',
      OneloText.badgeAvailableIn: 'Disponibile nel piano {plan}',
      OneloText.badgeUpgrade: 'Cambia piano',
      OneloText.errorNotAuthenticated: 'L’utente non ha effettuato l’accesso',
      OneloText.errorVerificationRateLimited: 'Al massimo 3 e-mail di verifica all’ora — riprova più tardi',
      OneloText.errorInvalidVerificationToken:
          'Questo link di verifica non è valido, è già stato usato, è stato sostituito da uno più recente o è scaduto',
    },
    'pt': {
      OneloText.close: 'Fechar',
      OneloText.tryAgain: 'Tentar novamente',
      OneloText.signingYouIn: 'A iniciar sessão…',
      OneloText.couldNotRefreshSignIn: 'Não foi possível atualizar o início de sessão. Tente novamente.',
      OneloText.couldNotConfirmAccess: 'Não foi possível confirmar o seu acesso. Tente novamente.',
      OneloText.couldNotStartSignIn: 'Não foi possível iniciar sessão. Tente novamente.',
      OneloText.signInTemporarilyUnavailable: 'O início de sessão está temporariamente indisponível. Tente novamente.',
      OneloText.connectionProblem: 'Problema de ligação. Verifique a sua rede e tente novamente.',
      OneloText.couldNotLoadFeedback: 'Não foi possível carregar o feedback. Tente novamente.',
      OneloText.couldNotLoad: 'Não foi possível carregar. Verifique a sua ligação e tente novamente.',
      OneloText.somethingWentWrong: 'Ocorreu um erro. Tente novamente.',
      OneloText.storeNotConfigured: 'A loja ainda não foi configurada. Contacte o apoio ao cliente.',
      OneloText.inAppStoreNotAllowed:
          'Não é possível comprar planos nesta aplicação. Os compradores compram na web e iniciam sessão aqui.',
      OneloText.badgeNew: 'Novo',
      OneloText.badgeBeta: 'Beta',
      OneloText.badgeComingSoon: 'Brevemente',
      OneloText.badgeAvailableIn: 'Disponível no plano {plan}',
      OneloText.badgeUpgrade: 'Mudar de plano',
      OneloText.errorNotAuthenticated: 'O utilizador não iniciou sessão',
      OneloText.errorVerificationRateLimited: 'No máximo 3 e-mails de verificação por hora — tente mais tarde',
      OneloText.errorInvalidVerificationToken:
          'Este link de verificação é inválido, já foi utilizado, foi substituído por um mais recente ou expirou',
    },
    'nl': {
      OneloText.close: 'Sluiten',
      OneloText.tryAgain: 'Opnieuw proberen',
      OneloText.signingYouIn: 'Je wordt ingelogd…',
      OneloText.couldNotRefreshSignIn: 'We konden het inloggen niet vernieuwen. Probeer het opnieuw.',
      OneloText.couldNotConfirmAccess: 'We konden je toegang niet bevestigen. Probeer het opnieuw.',
      OneloText.couldNotStartSignIn: 'We konden het inloggen niet starten. Probeer het opnieuw.',
      OneloText.signInTemporarilyUnavailable: 'Inloggen is tijdelijk niet beschikbaar. Probeer het opnieuw.',
      OneloText.connectionProblem: 'Verbindingsprobleem. Controleer je netwerk en probeer het opnieuw.',
      OneloText.couldNotLoadFeedback: 'Feedback kon niet worden geladen. Probeer het opnieuw.',
      OneloText.couldNotLoad: 'Laden is mislukt. Controleer je verbinding en probeer het opnieuw.',
      OneloText.somethingWentWrong: 'Er is iets misgegaan. Probeer het opnieuw.',
      OneloText.storeNotConfigured: 'De winkel is nog niet ingesteld. Neem contact op met de ondersteuning.',
      OneloText.inAppStoreNotAllowed:
          'In deze app kunnen geen abonnementen worden gekocht. Kopers kopen op het web en loggen hier in.',
      OneloText.badgeNew: 'Nieuw',
      OneloText.badgeBeta: 'Bèta',
      OneloText.badgeComingSoon: 'Binnenkort beschikbaar',
      OneloText.badgeAvailableIn: 'Beschikbaar in het plan {plan}',
      OneloText.badgeUpgrade: 'Plan wijzigen',
      OneloText.errorNotAuthenticated: 'De gebruiker is niet ingelogd',
      OneloText.errorVerificationRateLimited: 'Maximaal 3 verificatie-e-mails per uur — probeer het later opnieuw',
      OneloText.errorInvalidVerificationToken:
          'Deze verificatielink is ongeldig, al gebruikt, vervangen door een nieuwere of verlopen',
    },
  };
}

/// #1077 — what an App User is shown for [error] on an SDK screen (the store
/// and customer-portal windows), in the Page Language. A connection failure
/// says so; a store that is not set up or not allowed in this app says so;
/// anything else — a server's own message, a status code, a response body —
/// becomes "Something went wrong". The raw error is logged for the developer
/// under [context]. Parity with Swift `oneloAppUserMessage(for:context:)`.
String oneloAppUserMessage(Object error, {required String context}) {
  debugPrint('[$context] $error');
  if (error is OneloStoreInitiateException) {
    if (error.code == 'in_app_store_not_allowed') return OneloText.inAppStoreNotAllowed.text;
    if (error.code == 'store_not_configured') return OneloText.storeNotConfigured.text;
    // Built only by the transport catch in OneloStore (no response at all).
    if (error.message.startsWith('Network error')) return OneloText.connectionProblem.text;
    return OneloText.somethingWentWrong.text;
  }
  if (error is OneloPortalInitiateException) {
    // Built only by the transport catch in OneloCustomerPortal.
    if (error.message.startsWith('Network error')) return OneloText.connectionProblem.text;
    return OneloText.somethingWentWrong.text;
  }
  if (error is OneloNotSignedInException) return OneloText.errorNotAuthenticated.text;
  if (error is http.ClientException || error is TimeoutException) return OneloText.connectionProblem.text;
  return OneloText.somethingWentWrong.text;
}
