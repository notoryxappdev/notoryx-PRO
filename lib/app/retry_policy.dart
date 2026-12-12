/// How hard the app tries to deliver a direct message.
///
/// MeshCore: [directAttempts] along the known route, then the route is
/// reset and [floodAttempts] more go by flood, as the official MeshCore app
/// does. Each attempt waits for the radio's suggested timeout (at least
/// [minWait]) plus [extraWait]. Meshtastic retries in the firmware; the app
/// adds [meshtasticResends] fresh sends after a "no acknowledgement" failure
/// and gives up after [meshtasticTimeout] without any news.
class RetryPolicy {
  /// Preference holding the person's [directAttempts].
  static const prefDirect = 'retry.directAttempts';

  /// Preference holding the person's [floodAttempts].
  static const prefFlood = 'retry.floodAttempts';

  /// Range offered for [directAttempts]: at least the first send.
  static const directRange = (min: 1, max: 10);

  /// Range offered for [floodAttempts]: none means no flood fallback.
  static const floodRange = (min: 0, max: 5);

  const RetryPolicy({
    this.directAttempts = 3,
    this.floodAttempts = 2,
    this.minWait = const Duration(seconds: 5),
    this.extraWait = const Duration(seconds: 2),
    this.meshtasticResends = 1,
    this.meshtasticTimeout = const Duration(seconds: 90),
  });

  final int directAttempts;
  final int floodAttempts;
  final Duration minWait;
  final Duration extraWait;
  final int meshtasticResends;
  final Duration meshtasticTimeout;

  /// This policy with other attempt counts, kept in their ranges.
  RetryPolicy withAttempts({int? direct, int? flood}) => RetryPolicy(
    directAttempts: (direct ?? directAttempts).clamp(
      directRange.min,
      directRange.max,
    ),
    floodAttempts: (flood ?? floodAttempts).clamp(
      floodRange.min,
      floodRange.max,
    ),
    minWait: minWait,
    extraWait: extraWait,
    meshtasticResends: meshtasticResends,
    meshtasticTimeout: meshtasticTimeout,
  );

  /// How long to wait for an acknowledgement after one MeshCore attempt.
  Duration waitFor(int radioTimeoutMs) {
    final radio = Duration(milliseconds: radioTimeoutMs);
    return (radio > minWait ? radio : minWait) + extraWait;
  }
}
