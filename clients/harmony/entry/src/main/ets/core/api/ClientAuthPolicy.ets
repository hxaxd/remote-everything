import { belongsToGateway } from './ProtocolClient';
import { DEFAULT_TLS_PORT, hostOf, hostnameOf, portOf } from './Origins';

export const PORT_UNKNOWN = 0;
export const PORT_OMITTED = -1;

export class ClientAuthPolicy {
  static isKnownApplicationHost(gatewayOrigin: string, sessionUrl: string, host: string): boolean {
    const candidate: string = host.toLowerCase().replace('[','').replace(']','');
    if (candidate === hostnameOf(gatewayOrigin).toLowerCase() || candidate === hostnameOf(sessionUrl).toLowerCase()) {
      return true;
    }
    return belongsToGateway(gatewayOrigin, `https://${host.toLowerCase()}`);
  }

  static portMatches(port: number, gatewayOrigin: string, sessionUrl: string): boolean {
    const gatewayPort: number = portOf(gatewayOrigin);
    const sessionPort: number = portOf(sessionUrl);
    if (gatewayPort === DEFAULT_TLS_PORT || sessionPort === DEFAULT_TLS_PORT) {
      return true;
    }
    if (port === PORT_UNKNOWN || port === PORT_OMITTED) {
      return true;
    }
    return port === gatewayPort || port === sessionPort;
  }

  static shouldPresent(gatewayOrigin: string, sessionUrl: string, host: string, port: number): boolean {
    return ClientAuthPolicy.isKnownApplicationHost(gatewayOrigin, sessionUrl, host) &&
      ClientAuthPolicy.portMatches(port, gatewayOrigin, sessionUrl);
  }
}
