export class Cadence {
  static readonly nodeRefreshMs: number = 60000;

  static readonly catalogRefreshMs: number = 30000;

  static readonly controlPollMs: number = 1000;
  static readonly controlPollFactor: number = 1.5;
  static readonly controlPollCeilingMs: number = 5000;

  static readonly controlPollTimeoutMs: number = 60000;

  static readonly approvalPollMs: number = 5000;
  static readonly approvalFeedbackMinMs: number = 1500;

  static readonly probeTimeoutMs: number = 2000;

  static readonly requestTimeoutMs: number = 10000;
}
