import {
  SourceCodeEditor, SourceCodeEditorController, SourceEditorExtraAction
} from '../../components/SourceCodeEditor';

export { SourceCodeEditorController as YamlCodeEditorController, SourceEditorExtraAction };

@ComponentV2
export struct YamlCodeEditor {
  @Param initialText: string = '';
  @Param readOnly: boolean = false;
  @Param editorEnabled: boolean = true;
  @Param foreground: boolean = true;
  @Param reduceMotion: boolean = false;
  @Param showMeta: boolean = true;
  @Param extraActions: SourceEditorExtraAction[] = [];
  @Param controller: SourceCodeEditorController | undefined = undefined;
  @Event onDirtyChange: (dirty: boolean) => void = (_dirty: boolean): void => {};
  @Event onReadyChange: (ready: boolean) => void = (_ready: boolean): void => {};
  @Event onExtraAction: (key: string) => void = (_key: string): void => {};
  @Event onMetaChange: (lines: number, bytes: number) => void = (_lines: number, _bytes: number): void => {};

  build() {
    SourceCodeEditor({
      initialText: this.initialText,
      language: 'yaml',
      editorEnabled: this.editorEnabled && !this.readOnly,
      foreground: this.foreground,
      reduceMotion: this.reduceMotion,
      showMeta: this.showMeta,
      extraActions: this.extraActions,
      controller: this.controller,
      onDirtyChange: (dirty: boolean): void => this.onDirtyChange(dirty),
      onReadyChange: (ready: boolean): void => this.onReadyChange(ready),
      onExtraAction: (key: string): void => this.onExtraAction(key),
      onMetaChange: (lines: number, bytes: number): void => this.onMetaChange(lines, bytes)
    })
  }
}
