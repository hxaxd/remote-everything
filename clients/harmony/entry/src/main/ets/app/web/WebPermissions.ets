import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';

export class WebPermissions {
  static required(resources: string[]): Permissions[] | null {
    if (resources.length === 0) { return null; }
    const permissions: Permissions[] = [];
    for (const resource of resources) {
      if (resource === ProtectedResourceType.VIDEO_CAPTURE) {
        permissions.push('ohos.permission.CAMERA');
      } else if (resource === ProtectedResourceType.AUDIO_CAPTURE) {
        permissions.push('ohos.permission.MICROPHONE');
      } else {
        return null;
      }
    }
    return permissions;
  }

  static async requestMedia(event: OnPermissionRequestEvent, context: common.UIAbilityContext | null,
    allowed: () => boolean): Promise<void> {
    const resources: string[] = event.request.getAccessibleResource();
    const permissions: Permissions[] | null = WebPermissions.required(resources);
    if (permissions === null || context === null || !allowed()) {
      event.request.deny();
      return;
    }
    let granted: boolean = false;
    try {
      const result = await abilityAccessCtrl.createAtManager().requestPermissionsFromUser(context, permissions);
      granted = result.authResults.length === permissions.length &&
        result.authResults.every((status: number) => status === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED);
    } catch (error) {
      event.request.deny();
      return;
    }
    if (granted && allowed()) {
      event.request.grant(resources);
    } else {
      event.request.deny();
    }
  }

  static async requestLocation(event: OnGeolocationShowEvent, context: common.UIAbilityContext | null,
    allowed: () => boolean): Promise<void> {
    if (context === null || !allowed()) {
      event.geolocation.invoke(event.origin, false, false);
      return;
    }
    const permissions: Permissions[] = ['ohos.permission.LOCATION', 'ohos.permission.APPROXIMATELY_LOCATION'];
    try {
      const result = await abilityAccessCtrl.createAtManager().requestPermissionsFromUser(context, permissions);
      const granted: boolean = result.authResults.some((status: number) => status === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED);
      event.geolocation.invoke(event.origin, granted && allowed(), false);
    } catch (error) {
      event.geolocation.invoke(event.origin, false, false);
    }
  }
}
