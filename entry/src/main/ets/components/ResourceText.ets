import { common } from '@kit.AbilityKit';
import { UIContext } from '@kit.ArkUI';

function collectResourceArgs(params: Object[] | undefined, start: number): Array<string | number> {
  const args: Array<string | number> = [];
  if (params === undefined) {
    return args;
  }
  for (let index = start; index < params.length; index++) {
    const argument: Object = params[index];
    if (typeof argument === 'string' || typeof argument === 'number') {
      args.push(argument);
    }
  }
  return args;
}

export function uiResourceText(context: UIContext, text: ResourceStr): string {
  if (typeof text === 'string') {
    return text;
  }
  const manager = (context.getHostContext() as common.Context).resourceManager;
  // 动态 $r(expr, ...args) 编译后 id 为 -1，params[0] 是资源名，后续才是格式参数；
  // 静态 $r('app.string.xxx', ...args) 具有真实数字 id，params 从下标 0 起全是格式参数。
  if (text.id === -1) {
    const rawName = text.params !== undefined && text.params.length > 0 && typeof text.params[0] === 'string' ?
      text.params[0] : '';
    const dot = rawName.lastIndexOf('.');
    const name = dot >= 0 ? rawName.slice(dot + 1) : rawName;
    if (name === '') {
      return '';
    }
    const args = collectResourceArgs(text.params, 1);
    return args.length > 0 ? manager.getStringByNameSync(name, ...args) : manager.getStringByNameSync(name);
  }
  const args = collectResourceArgs(text.params, 0);
  return args.length > 0 ? manager.getStringSync(text.id, ...args) : manager.getStringSync(text.id);
}
