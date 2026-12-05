import { AppIcon } from './AppIcon';

const APP_GLYPHS: Record<string, Resource> = {
  'search': $r('sys.symbol.magnifyingglass'),
  'more': $r('sys.symbol.ellipsis_circle'),
  'bolt': $r('sys.symbol.bolt'),
  'locate': $r('sys.symbol.scope'),
  'chevronDown': $r('sys.symbol.chevron_down'),
  'chevronUp': $r('sys.symbol.chevron_up'),
  'close': $r('sys.symbol.xmark'),
  'pin': $r('sys.symbol.pin'),
  'check': $r('sys.symbol.checkmark'),
  'clock': $r('sys.symbol.clock'),
  'appsList': $r('sys.symbol.list_bullet'),
  'sort': $r('sys.symbol.sort'),
  'dashboard': $r('sys.symbol.square_grid_2x2'),
  'textSize': $r('sys.symbol.textformat'),
  'iconTile': $r('sys.symbol.picture'),
  'eyeOff': $r('sys.symbol.eye_slash'),
  'edit': $r('sys.symbol.pencil_line'),
  'proxies': $r('sys.symbol.paperplane'),
  'profiles': $r('sys.symbol.doc_text'),
  'tools': $r('sys.symbol.wrench_and_screwdriver'),
  'connections': $r('sys.symbol.connection'),
  'target': $r('sys.symbol.scope'),
  'arrowUp': $r('sys.symbol.arrow_up'),
  'arrowDown': $r('sys.symbol.arrow_down'),
  'sync': $r('sys.symbol.arrow_2_circlepath'),
  'add': $r('sys.symbol.plus'),
  'remove': $r('sys.symbol.minus'),
  'rules': $r('sys.symbol.list_bullet'),
  'layers': $r('sys.symbol.layer'),
  'status': $r('sys.symbol.waveform_path_ecg_square'),
  'verified': $r('sys.symbol.checkmark_shield'),
  'swap': $r('sys.symbol.arrow_left_arrow_right'),
  'split': $r('sys.symbol.route'),
  'speed': $r('sys.symbol.gauge_with_dots_needle_33percent'),
  'memory': $r('sys.symbol.memory_module'),
  'usage': $r('sys.symbol.histogram'),
  'devices': $r('sys.symbol.nearby_devices'),
  'vpn': $r('sys.symbol.key_shield'),
  'wifi': $r('sys.symbol.wifi'),
  'copy': $r('sys.symbol.rectangle_on_rectangle'),
  'chevronForward': $r('sys.symbol.chevron_right'),
  'arrowForward': $r('sys.symbol.arrow_right'),
  'link': $r('sys.symbol.link'),
  'save': $r('sys.symbol.plus_circle'),
  'power': $r('sys.symbol.power'),
  'play': $r('sys.symbol.play'),
  'pause': $r('sys.symbol.pause')
};

// 应用图标名 → 设计稿「粗线圆润」图标集里的键；没有对应图标的名字继续用系统符号。
const BOLD_KEYS: Record<string, string> = {
  'bolt': 'speedtest', 'pin': 'prefer', 'wrench': 'tools',
  'search': 'search', 'more': 'more', 'locate': 'locate', 'chevronDown': 'expand', 'chevronUp': 'collapse',
  'close': 'close', 'check': 'done', 'clock': 'expiry', 'sort': 'sort', 'dashboard': 'dashboard',
  'textSize': 'textSize', 'iconTile': 'image', 'eyeOff': 'hide', 'edit': 'edit', 'proxies': 'proxies',
  'profiles': 'profiles', 'tools': 'tools', 'connections': 'connections', 'target': 'locate',
  'arrowUp': 'upload', 'arrowDown': 'download', 'sync': 'sync', 'add': 'add', 'remove': 'remove',
  'rules': 'addedRules', 'layers': 'group', 'status': 'serviceStatus', 'verified': 'verified',
  'swap': 'switch', 'split': 'split', 'speed': 'speedtest', 'memory': 'memory', 'usage': 'traffic',
  'devices': 'lan', 'vpn': 'vpn', 'wifi': 'network', 'copy': 'copy', 'chevronForward': 'forward',
  'arrowForward': 'jump', 'link': 'link', 'save': 'add', 'power': 'power', 'play': 'start', 'pause': 'pause'
};

@ComponentV2
export struct AppGlyph {
  @Param name: string = 'search';
  @Param iconSize: number = 24;
  @Param iconColor: ResourceColor = $r('sys.color.icon_primary');
  @Param solid: boolean = false;

  build() {
    if (BOLD_KEYS[this.name] !== undefined) {
      AppIcon({ name: BOLD_KEYS[this.name], iconSize: this.iconSize, iconColor: this.iconColor, solid: this.solid })
        .hitTestBehavior(HitTestMode.None)
    } else {
      SymbolGlyph(APP_GLYPHS[this.name])
        .fontSize(this.iconSize)
        .fontColor([this.iconColor])
        .width(this.iconSize)
        .height(this.iconSize)
        .hitTestBehavior(HitTestMode.None)
    }
  }
}
