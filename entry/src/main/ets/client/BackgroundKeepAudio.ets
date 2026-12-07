// 静音音频保活驱动（ADR-0051）：注册 AVSession 并以静音混音输出零值 PCM，
// 满足 audioPlayback 长时任务的播控会话与播放状态一致性检查，且不抢占其他应用音频焦点。
// API 26 在长时间静音时可能发出 SYSTEM_SUSPEND_AUDIO_PLAYBACK_MUTE（16）暂停任务，由上层状态机如实呈现。
import { common, WantAgent } from '@kit.AbilityKit';
import lazy { audio } from '@kit.AudioKit';
import lazy { avSession } from '@kit.AVSessionKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0A11;
const TAG = 'BackgroundKeep';
const SESSION_TAG = 'ArkClashKeepAlive';
const ASSET_ID = 'arkclash-keep-alive';

export function isAudioKeepSupported(): boolean {
  return canIUse('SystemCapability.Multimedia.Audio.Core') &&
    canIUse('SystemCapability.Multimedia.Audio.Renderer') &&
    canIUse('SystemCapability.Multimedia.AVSession.Core');
}

export class AudioKeepDriver {
  private session?: avSession.AVSession;
  private renderer?: audio.AudioRenderer;
  private active: boolean = false;
  private onUserPaused?: () => void;
  private readonly writeSilent: audio.AudioRendererWriteDataCallback =
    (buffer: ArrayBuffer): audio.AudioDataCallbackResult => {
      new Uint8Array(buffer).fill(0);
      return canIUse('SystemCapability.Multimedia.Audio.Core') ?
        audio.AudioDataCallbackResult.VALID : (0 as audio.AudioDataCallbackResult);
    };

  async start(context: common.UIAbilityContext, agent: WantAgent, title: string,
    onUserPaused: () => void): Promise<boolean> {
    if (!canIUse('SystemCapability.Multimedia.Audio.Core') ||
      !canIUse('SystemCapability.Multimedia.Audio.Renderer') ||
      !canIUse('SystemCapability.Multimedia.AVSession.Core')) {
      return false;
    }
    await this.stop();
    this.onUserPaused = onUserPaused;
    try {
      const session = await avSession.createAVSession(context, SESSION_TAG, 'audio');
      this.session = session;
      await session.setLaunchAbility(agent);
      await session.setAVMetadata({
        assetId: ASSET_ID,
        title: title,
        artist: 'ArkClash'
      });
      session.on('play', (): void => { this.resumePlayback(); });
      session.on('pause', (): void => { this.handleExternalStop(); });
      session.on('stop', (): void => { this.handleExternalStop(); });
      await session.setAVPlaybackState({
        state: avSession.PlaybackState.PLAYBACK_STATE_PLAY
      });
      await session.activate();

      const options: audio.AudioRendererOptions = {
        streamInfo: {
          samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
          channels: audio.AudioChannel.CHANNEL_1,
          sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
          encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
        },
        rendererInfo: {
          // setSilentModeAndMixWithOthers 要求流类型为 MUSIC / MOVIE / AUDIOBOOK。
          usage: audio.StreamUsage.STREAM_USAGE_MUSIC,
          rendererFlags: 0
        }
      };
      const renderer = await audio.createAudioRenderer(options);
      this.renderer = renderer;
      renderer.setSilentModeAndMixWithOthers(true);
      renderer.on('writeData', this.writeSilent);
      await renderer.start();
      this.active = true;
      return true;
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'audio driver start failed %{public}d', (error as BusinessError).code ?? -1);
      await this.stop();
      return false;
    }
  }

  async stop(): Promise<void> {
    this.active = false;
    this.onUserPaused = undefined;
    const renderer = this.renderer;
    this.renderer = undefined;
    const session = this.session;
    this.session = undefined;

    if (renderer !== undefined) {
      try {
        renderer.off('writeData');
      } catch (_error) {}
      try {
        await renderer.stop();
      } catch (_error) {}
      try {
        await renderer.release();
      } catch (_error) {}
    }

    if (session !== undefined) {
      try {
        session.off('play');
        session.off('pause');
        session.off('stop');
      } catch (_error) {}
      try {
        await session.deactivate();
      } catch (_error) {}
      try {
        await session.destroy();
      } catch (_error) {}
    }
  }

  private resumePlayback(): void {
    const renderer = this.renderer;
    const session = this.session;
    if (!this.active || renderer === undefined) {
      return;
    }
    renderer.start().catch((): void => {});
    session?.setAVPlaybackState({
      state: avSession.PlaybackState.PLAYBACK_STATE_PLAY
    }).catch((): void => {});
  }

  private handleExternalStop(): void {
    if (!this.active) {
      return;
    }
    const callback = this.onUserPaused;
    this.stop().catch((): void => {});
    callback?.();
  }
}
