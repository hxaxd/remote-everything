import { common } from '@kit.AbilityKit';
import { picker } from '@kit.CoreFileKit';
import { uniformTypeDescriptor } from '@kit.ArkData';
import { photoAccessHelper } from '@kit.MediaLibraryKit';

const MAX_PICKED_FILES = 9;

export function showWebFileChooser(event: OnShowFileSelectorEvent, context: common.UIAbilityContext | null): boolean {
  const accepts: string[] = event.fileSelector.getAcceptType();
  const multiple: boolean = event.fileSelector.getMode() === FileSelectorMode.FileOpenMultipleMode;
  if (context === null) {
    event.result.handleFileList([]);
  } else if (accepts.length > 0 && accepts.every((type: string) => type.startsWith('image/') || type.startsWith('video/'))) {
    pickPhotos(event, multiple, accepts);
  } else {
    pickDocuments(context, event, multiple);
  }
  return true;
}

function pickPhotos(event: OnShowFileSelectorEvent, multiple: boolean, accepts: string[]): void {
  const options: photoAccessHelper.PhotoSelectOptions = new photoAccessHelper.PhotoSelectOptions();
  options.MIMEType = accepts.every((accept: string) => accept.startsWith('image/')) ? photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE :
    accepts.every((accept: string) => accept.startsWith('video/')) ? photoAccessHelper.PhotoViewMIMETypes.VIDEO_TYPE : photoAccessHelper.PhotoViewMIMETypes.IMAGE_VIDEO_TYPE;
  options.maxSelectNumber = multiple ? MAX_PICKED_FILES : 1;
  const photoPicker: photoAccessHelper.PhotoViewPicker = new photoAccessHelper.PhotoViewPicker();
  photoPicker.select(options).then((result: photoAccessHelper.PhotoSelectResult) => {
    event.result.handleFileList(result.photoUris);
  }).catch((error: Object) => {
    event.result.handleFileList([]);
  });
}

function pickDocuments(context: common.UIAbilityContext, event: OnShowFileSelectorEvent, multiple: boolean): void {
  const options: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
  const extensions: string[] = [];
  let canFilter: boolean = true;
  for (const accept of event.fileSelector.getAcceptType()) {
    if (/^\.[a-zA-Z0-9]+$/.test(accept)) { extensions.push(accept); continue; }
    try {
      const types: string[] = uniformTypeDescriptor.getUniformDataTypesByMIMEType(accept);
      let found: boolean = false;
      for (const type of types) {
        for (const extension of uniformTypeDescriptor.getTypeDescriptor(type).filenameExtensions) {
          extensions.push(extension.startsWith('.') ? extension : `.${extension}`); found = true;
        }
      }
      if (!found) { canFilter = false; }
    } catch (error) { canFilter = false; }
  }
  if (canFilter && extensions.length > 0) { options.fileSuffixFilters = [Array.from(new Set<string>(extensions)).join(',')]; }
  options.maxSelectNumber = multiple ? MAX_PICKED_FILES : 1;
  const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
  documentPicker.select(options).then((uris: string[]) => {
    event.result.handleFileList(uris);
  }).catch((error: Object) => {
    event.result.handleFileList([]);
  });
}
