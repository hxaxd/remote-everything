import { connection } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';

export class NetworkEnvironment {
  private current: number = -1;
  private generation: number = 0;
  private listener: connection.NetConnection | null = null;

  onNetworkChange?: () => void;

  start(): void {
    if (this.listener !== null) {
      return;
    }
    try {
      const listener: connection.NetConnection = connection.createNetConnection();
      const changed = (): void => {
        this.generation += 1;
        if (this.onNetworkChange !== undefined) {
          this.onNetworkChange();
        }
      };
      listener.on('netAvailable', changed);
      listener.on('netLost', changed);
      listener.on('netCapabilitiesChange', changed);
      listener.register((error: BusinessError) => {
        if (error !== undefined) {
          this.generation += 1;
        }
      });
      this.listener = listener;
    } catch (error) {
      this.listener = null;
    }
  }

  key(): string {
    const netId: number = this.defaultNetworkId();
    if (netId !== this.current) {
      this.current = netId;
      this.generation += 1;
    }
    return `${netId}.${this.generation}`;
  }

  offline(): boolean {
    try {
      return !connection.hasDefaultNetSync();
    } catch (error) {
      return false;
    }
  }

  describe(): string {
    if (this.defaultNetworkId() <= 0) {
      return 'offline';
    }
    let capabilities: connection.NetCapabilities | null = null;
    try {
      capabilities = connection.getNetCapabilitiesSync(connection.getDefaultNetSync());
    } catch (error) {
      capabilities = null;
    }
    if (capabilities === null) {
      return 'unknown';
    }
    return `${bearerName(capabilities.bearerTypes)} · internet ${capabilityMark(capabilities.networkCap,
      connection.NetCap.NET_CAPABILITY_VALIDATED)} · vpn ${bearerMark(capabilities.bearerTypes,
      connection.NetBearType.BEARER_VPN)}`;
  }

  private defaultNetworkId(): number {
    try {
      const handle: connection.NetHandle = connection.getDefaultNetSync();
      return handle.netId;
    } catch (error) {
      return -1;
    }
  }
}

function bearerName(bearers: connection.NetBearType[]): string {
  if (bearers.includes(connection.NetBearType.BEARER_WIFI)) {
    return 'wifi';
  }
  if (bearers.includes(connection.NetBearType.BEARER_CELLULAR)) {
    return 'cellular';
  }
  if (bearers.includes(connection.NetBearType.BEARER_ETHERNET)) {
    return 'ethernet';
  }
  if (bearers.includes(connection.NetBearType.BEARER_VPN)) {
    return 'vpn';
  }
  return 'other';
}

function capabilityMark(values: connection.NetCap[] | undefined, value: connection.NetCap): string {
  if (values === undefined) {
    return '✗';
  }
  return values.includes(value) ? '✓' : '✗';
}

function bearerMark(values: connection.NetBearType[] | undefined, value: connection.NetBearType): string {
  if (values === undefined) {
    return '✗';
  }
  return values.includes(value) ? '✓' : '✗';
}
