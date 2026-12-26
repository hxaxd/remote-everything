import { JsonError } from '../json/Strict';
import { AppInfo } from '../model/Models';

export function appCodeMatchesFlags(code: string, enabled: boolean, running: boolean): boolean {
  if (code === 'ready') {
    return enabled && running;
  }
  if (code === 'starting') {
    return enabled && !running;
  }
  if (code === 'stopping') {
    return !enabled && running;
  }
  if (code === 'stopped') {
    return !enabled && !running;
  }
  return false;
}

export function validateAppDto(appId: string, code: string, enabled: boolean, running: boolean): void {
  if (!appCodeMatchesFlags(code, enabled, running)) {
    throw new JsonError(`the application ${appId} carries a code that contradicts enabled and running`);
  }
}

export function validateCatalog(computerConnected: boolean, code: string, apps: AppInfo[]): void {
  if (computerConnected !== (code === 'ready')) {
    throw new JsonError('the catalog code contradicts computer_connected');
  }
  if (!computerConnected && apps.length > 0) {
    throw new JsonError('an offline catalog still lists applications');
  }
  const seen: Set<string> = new Set<string>();
  for (const app of apps) {
    if (seen.has(app.id)) {
      throw new JsonError(`the catalog answer lists the application ${app.id} twice`);
    }
    seen.add(app.id);
  }
}

export function validateControl(code: string, enabled: boolean, running: boolean,
  errorCode: string | null): void {
  if (code === 'ready' || code === 'starting' || code === 'stopping' || code === 'stopped') {
    if (!appCodeMatchesFlags(code, enabled, running)) {
      throw new JsonError('the control code contradicts enabled and running');
    }
  }
  if (errorCode !== null && errorCode !== 'stop_command_failed') {
    throw new JsonError('the control answer names an error this client does not know');
  }
}

export function validateActivation(computerConnected: boolean, code: string): void {
  if (!computerConnected || code !== 'ready') {
    throw new JsonError('an activation is not a connected catalog');
  }
}
