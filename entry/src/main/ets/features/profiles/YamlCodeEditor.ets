import { SourceCodeEditor, SourceCodeEditorController } from '../../components/SourceCodeEditor';

export { SourceCodeEditorController as YamlCodeEditorController };

@ComponentV2
export struct YamlCodeEditor {
  @Param initialText: string = '';
  @Param readOnly: boolean = false;
  @Param editorEnabled: boolean = true;
  @Param foreground: boolean = true;
  @Param reduceMotion: boolean = false;
  @Param controller: SourceCodeEditorController | undefined = undefined;
  @Event onDirtyChange: (dirty: boolean) => void = (_dirty: boolean): void => {};
  @Event onReadyChange: (ready: boolean) => void = (_ready: boolean): void => {};

  build() {
    SourceCodeEditor({
      initialText: this.initialText,
      language: 'yaml',
      editorEnabled: this.editorEnabled && !this.readOnly,
      foreground: this.foreground,
      reduceMotion: this.reduceMotion,
      controller: this.controller,
      onDirtyChange: (dirty: boolean): void => this.onDirtyChange(dirty),
      onReadyChange: (ready: boolean): void => this.onReadyChange(ready)
    })
  }
}
