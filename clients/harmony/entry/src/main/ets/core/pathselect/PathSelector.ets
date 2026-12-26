import { GatewayPath, Node } from '../model/Models';

export class PathSelector {
  private environment: string = '';
  private remembered: Map<string, string> = new Map<string, string>();

  constructor() {}

  route(node: Node): Node {
    const chosen: GatewayPath | null = this.choose(node);
    return new Node(node.id, node.name, node.paths.length === 0 || chosen === null
      ? node.paths
      : [chosen].concat(node.paths.filter((path: GatewayPath) => path.origin !== chosen.origin)));
  }

  choose(node: Node): GatewayPath | null {
    let best: GatewayPath | null = null;
    for (const path of node.paths) {
      if (path.reachable !== true) {
        continue;
      }
      if (best === null || this.better(path, best)) {
        best = path;
      }
    }
    if (best === null) {
      return null;
    }
    const rememberedOrigin: string | undefined = this.remembered.get(node.id);
    if (rememberedOrigin !== undefined && rememberedOrigin !== best.origin) {
      for (const path of node.paths) {
        if (path.origin === rememberedOrigin && path.reachable === true) {
          if (path.isPrivate === best.isPrivate) {
            return path;
          }
          break;
        }
      }
    }
    return best;
  }

  private better(candidate: GatewayPath, current: GatewayPath): boolean {
    if (candidate.isPrivate !== current.isPrivate) {
      return candidate.isPrivate;
    }
    const candidateLatency: number = candidate.latencyMs ?? Number.MAX_SAFE_INTEGER;
    const currentLatency: number = current.latencyMs ?? Number.MAX_SAFE_INTEGER;
    if (candidateLatency !== currentLatency) {
      return candidateLatency < currentLatency;
    }
    return false;
  }

  forget(nodeId: string): void {
    this.remembered.delete(nodeId);
  }

  remember(routed: Node[]): void {
    for (const node of routed) {
      if (node.paths.length > 0) {
        this.remembered.set(node.id, node.paths[0].origin);
      }
    }
  }

  setEnvironment(key: string): void {
    if (key === this.environment) {
      return;
    }
    this.environment = key;
    this.remembered = new Map<string, string>();
  }
}
