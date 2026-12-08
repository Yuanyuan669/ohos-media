import media from '@ohos.multimedia.media';
import audio from '@ohos.multimedia.audio';
import fs from '@ohos.file.fs';
import image from '@ohos.multimedia.image';
import picker from '@ohos.file.picker';
import avSession from '@ohos.multimedia.avsession';
import backgroundTaskManager from '@ohos.resourceschedule.backgroundTaskManager';
import wantAgent from '@ohos.app.ability.wantAgent';
import common from '@ohos.app.ability.common';
import Want from '@ohos.app.ability.Want';
import window from '@ohos.window';
import display from '@ohos.display';
import hevcdec from 'libhevcdec.so';
import { BusinessError } from '@ohos.base';
import { Log } from '../common/Logger';
import { listMedia, isVideo, isAudio, extOf, humanMs, copyByFd } from '../common/MediaLib';

const BUNDLE: string = 'com.local.media';
const ABILITY: string = 'EntryAbility';

interface SoftInfo {
  width: number;
  height: number;
  fps: number;
  durationMs: number;
  frames: number;
}

interface PlayPos {
  name: string;
  pos: number;
}

@Entry
@Component
struct Index {
  @State files: string[] = [];
  @State selected: string = '';
  @State playState: string = 'idle';
  @State positionMs: number = 0;
  @State durationMs: number = 0;
  @State bgInfo: string = '';
  @State busy: boolean = false;
  @State videoCount: number = 0;
  @State isVideoMode: boolean = false;
  @State fullscreen: boolean = false;
  @State landW: number = 0;
  @State landH: number = 0;
  @State boxW: number = 0;
  @State boxH: number = 0;
  @State fillMode: boolean = true;
  @State hintText: string = '';
  @State hintVisible: boolean = false;
  @State showCtl: boolean = true;
  private ctlTimer: number = -1;
  private videoW: number = 0;
  private videoH: number = 0;
  private xc: XComponentController = new XComponentController();
  @State softMode: boolean = false;
  @State softPixel: image.PixelMap | null = null;
  private softTimer: number = -1;
  private softW: number = 0;
  private softH: number = 0;
  private softBusy: boolean = false;
  private softTicks: number = 0;
  private softStart: number = 0;

  private player: media.AVPlayer | null = null;
  private playFd: number = -1;
  private timer: number = -1;
  private session: avSession.AVSession | null = null;
  private bgStarted: boolean = false;
  private positions: PlayPos[] = [];
  private hintTimer: number = -1;
  private volumeLevel: number = 0.5;
  private brightnessLevel: number = 0.6;
  private panMode: string = '';
  private panBasePos: number = 0;
  private panBaseVolume: number = 0.5;
  private panBaseBrightness: number = 0.6;
  private panPreview: number = 0;
  private touchDownX: number = 0;
  private touchDownY: number = 0;
  private touchMoved: boolean = false;
  private lastTapAt: number = 0;

  aboutToAppear(): void {
    try {
      Log.info('hevc module v=' + hevcdec.version());
      this.refreshFiles();
    } catch (e) {
      Log.warn('hevc module load failed');
    }
    this.loadState();
  }

  onPageHide(): void {
    this.savePosition();
  }

  private statePath(): string {
    const dir = this.mediaDir();
    try {
      fs.mkdirSync(dir);
    } catch (e) {
    }
    return dir + '/positions.json';
  }

  private async loadState(): Promise<void> {
    try {
      const raw = fs.readTextSync(this.statePath());
      if (raw.length > 2) {
        this.positions = JSON.parse(raw) as PlayPos[];
      }
    } catch (e) {
      Log.warn('media state load failed');
    }
    try {
      this.volumeLevel = await audio.getAudioManager().getVolume(audio.AudioVolumeType.MEDIA);
    } catch (e) {
      Log.warn('volume init failed');
    }
  }

  onBackPress(): boolean {
    if (this.fullscreen) {
      this.setFullscreen(false);
      return true;
    }
    return false;
  }

  private mediaDir(): string {
    const ctx = getContext(this) as common.UIAbilityContext;
    return ctx.filesDir + '/media';
  }

  private refreshFiles(): void {
    const d: string = this.mediaDir();
    this.files = listMedia(d).filter((n: string) => n !== 'positions.json');
    this.videoCount = 0;
  }

  private startTimer(): void {
    this.stopTimer();
    this.timer = setInterval(() => {
      const p = this.player;
      if (p === null) {
        return;
      }
      this.playState = p.state;
      this.positionMs = p.currentTime;
      if (p.duration > 0) {
        this.durationMs = p.duration;
      }
    }, 500);
  }

  private stopTimer(): void {
    if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  private startSoftTimer(): void {
    this.stopSoftTimer();
    this.softTimer = setInterval(() => {
      if (!this.softMode || this.player === null || this.softW <= 0 || this.softBusy) {
        return;
      }
      try {
        const buf: ArrayBuffer | null = hevcdec.frameAt(this.positionMs) as ArrayBuffer | null;
        if (buf === null) {
          return;
        }
        const opt: image.InitializationOptions = {
          size: { width: this.softW, height: this.softH },
          pixelFormat: image.PixelMapFormat.RGBA_8888,
          editable: false
        };
        this.softBusy = true;
        image.createPixelMap(buf, opt).then((pm: image.PixelMap) => {
          if (this.softPixel !== null) {
            this.softPixel.release();
          }
            this.softPixel = pm;
          this.softBusy = false;
          if (this.softTicks === 0) {
            this.softStart = Date.now();
          }
          this.softTicks++;
          if (this.softTicks % 25 === 0) {
            const dt = Date.now() - this.softStart;
            Log.info('soft render fps ~' + (dt > 0 ? (this.softTicks * 1000 / dt).toFixed(1) : '0'));
          }
        }).catch(() => {
          this.softBusy = false;
        });
      } catch (e) {
      }
    }, 80);
  }

  private stopSoftTimer(): void {
    if (this.softTimer >= 0) {
      clearInterval(this.softTimer);
      this.softTimer = -1;
    }
  }

  private closePlayer(): void {
    this.savePosition();
    this.stopTimer();
    this.stopSoftTimer();
    try {
      hevcdec.close();
    } catch (e) {
    }
    this.softMode = false;
    if (this.softPixel !== null) {
      try {
        this.softPixel.release();
      } catch (e) {
      }
      this.softPixel = null;
    }
    if (this.player !== null) {
      try {
        this.player.release();
      } catch (e) {
        Log.warn('release failed');
      }
      this.player = null;
    }
    if (this.playFd >= 0) {
      try {
        fs.closeSync(this.playFd);
      } catch (e) {
        Log.warn('close fd failed');
      }
      this.playFd = -1;
    }
    this.positionMs = 0;
    this.durationMs = 0;
    this.playState = 'idle';
  }

  private async ensureSession(): Promise<void> {
    if (this.session !== null) {
      return;
    }
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const s: avSession.AVSession = await avSession.createAVSession(ctx, 'media-player', 'audio');
      this.session = s;
      await s.setAVMetadata({ assetId: this.selected, title: this.selected, artist: '本地媒体', duration: this.durationMs });
      await s.activate();
    } catch (e) {
      const err = e as BusinessError;
      Log.warn('avsession failed code=' + err.code + ' ' + err.message);
    }
  }

  private async ensureBackground(): Promise<void> {
    if (this.bgStarted) {
      return;
    }
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const want: Want = { bundleName: BUNDLE, abilityName: ABILITY };
      const info: wantAgent.WantAgentInfo = {
        wants: [want],
        operationType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      };
      const agent = await wantAgent.getWantAgent(info);
      await backgroundTaskManager.startBackgroundRunning(ctx, backgroundTaskManager.BackgroundMode.AUDIO_PLAYBACK, agent);
      this.bgStarted = true;
      this.bgInfo = '后台播放中';
    } catch (e) {
      const err = e as BusinessError;
      this.bgInfo = '后台失败(' + err.code + ')';
    }
  }

  private async stopBackground(): Promise<void> {
    if (!this.bgStarted) {
      return;
    }
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      await backgroundTaskManager.stopBackgroundRunning(ctx);
    } catch (e) {
      Log.warn('stop background failed');
    }
    this.bgStarted = false;
    this.bgInfo = '';
  }

  private delay(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(() => {
        resolve();
      }, ms);
    });
  }

  private async waitSurface(timeoutMs: number): Promise<string> {
    const start: number = Date.now();
    while (Date.now() - start < timeoutMs) {
      const sid: string = this.xc.getXComponentSurfaceId();
      if (sid.length > 0) {
        return sid;
      }
      await this.delay(50);
    }
    return '';
  }

  private async layoutFullscreenBox(win: window.Window): Promise<void> {
    const dis = display.getDefaultDisplaySync();
    this.landW = px2vp(dis.height);
    this.landH = px2vp(dis.width);
    let w = this.landW;
    let h = this.landH;
    const vw = this.softMode ? this.softW : this.videoW;
    const vh = this.softMode ? this.softH : this.videoH;
    if (!this.fillMode && vw > 0 && vh > 0) {
      const ar = vw / vh;
      if (w / h > ar) {
        w = h * ar;
      } else {
        h = w / ar;
      }
    }
    this.boxW = w;
    this.boxH = h;
    if (this.player !== null) {
      this.player.videoScaleType = this.fillMode
        ? media.VideoScaleType.VIDEO_SCALE_TYPE_FIT_CROP
        : media.VideoScaleType.VIDEO_SCALE_TYPE_FIT;
    }
    await this.delay(200);
    if (!this.softMode) {
      this.xc.setXComponentSurfaceSize({ surfaceWidth: vp2px(w), surfaceHeight: vp2px(h) });
    }
    Log.info('fullscreen box ' + Math.round(w) + 'x' + Math.round(h) + ' fill=' + this.fillMode);
  }

  private async toggleFill(): Promise<void> {
    this.fillMode = !this.fillMode;
    if (this.fullscreen) {
      const ctx = getContext(this) as common.UIAbilityContext;
      const win: window.Window = await window.getLastWindow(ctx);
      await this.layoutFullscreenBox(win);
    }
  }

  private async setFullscreen(on: boolean): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const win: window.Window = await window.getLastWindow(ctx);
      await win.setPreferredOrientation(window.Orientation.PORTRAIT);
      await win.setWindowLayoutFullScreen(on);
      if (on) {
        await win.setWindowSystemBarEnable([]);
        win.setWindowBackgroundColor('#000000');
        await this.layoutFullscreenBox(win);
      } else {
        await win.setWindowSystemBarEnable(['status', 'navigation']);
        if (this.player !== null) {
          this.player.videoScaleType = media.VideoScaleType.VIDEO_SCALE_TYPE_FIT;
        }
        const rect = win.getWindowProperties().windowRect;
        await this.delay(200);
        this.xc.setXComponentSurfaceSize({ surfaceWidth: rect.width, surfaceHeight: vp2px(220) });
      }
      this.fullscreen = on;
    } catch (e) {
      Log.warn('fullscreen failed ' + JSON.stringify(e));
      this.fullscreen = on;
    }
    if (on) {
      this.pokeControls();
    } else {
      clearTimeout(this.ctlTimer);
      this.showCtl = true;
    }
  }

  private pokeControls(): void {
    this.showCtl = true;
    clearTimeout(this.ctlTimer);
    this.ctlTimer = setTimeout(() => {
      this.showCtl = false;
    }, 2500);
  }

  private async loadAndPlay(name: string): Promise<void> {
    this.busy = true;
    this.closePlayer();
    this.selected = name;
    const path = this.mediaDir() + '/' + name;
    try {
      this.playFd = fs.openSync(path, fs.OpenMode.READ_ONLY).fd;
      const p: media.AVPlayer = await media.createAVPlayer();
      this.player = p;
      p.on('stateChange', (state: string) => {
        this.playState = state;
        if (state === 'completed') {
          if (this.isAudioOnly(this.selected)) {
            this.next();
          } else if (this.softMode) {
            this.stopSoftTimer();
          }
        }
      });
      p.on('error', (err: BusinessError) => {
        this.playState = 'error';
        Log.warn('player error ' + err.code + ' ' + err.message);
      });
      p.on('timeUpdate', (t: number) => {
        this.positionMs = t;
      });
      p.fdSrc = { fd: this.playFd };
      const ready: boolean = await this.waitInitialized(p);
      if (!ready) {
        throw new Error('player not initialized');
      }
      let soft: boolean = false;
      if (isVideo(name)) {
        try {
          const sf = fs.openSync(path, fs.OpenMode.READ_ONLY);
          const meta: string = hevcdec.openFd(sf.fd) as string;
          fs.closeSync(sf);
          if (meta.length > 1) {
            const mi: SoftInfo = JSON.parse(meta) as SoftInfo;
            soft = mi.width > 0 && mi.height > 0;
            if (soft) {
              this.softMode = true;
              this.softW = mi.width;
              this.softH = mi.height;
              Log.info('soft hevc ' + meta);
            }
          }
        } catch (e) {
          Log.warn('soft probe failed');
        }
        if (!soft) {
          hevcdec.close();
        }
        if (this.fullscreen) {
          await this.setFullscreen(false);
        }
        this.isVideoMode = true;
        if (!soft) {
          await this.delay(200);
          const sid: string = await this.waitSurface(4000);
          if (sid.length === 0) {
            throw new Error('no surface');
          }
          p.surfaceId = sid;
        }
      } else {
        hevcdec.close();
        this.softMode = false;
        if (this.fullscreen) {
          await this.setFullscreen(false);
        }
        this.isVideoMode = false;
      }
      await p.prepare();
      if (isVideo(name)) {
        p.videoScaleType = media.VideoScaleType.VIDEO_SCALE_TYPE_FIT;
        if (this.softMode) {
          this.videoW = this.softW;
          this.videoH = this.softH;
        } else if (p.width > 0 && p.height > 0) {
          this.videoW = p.width;
          this.videoH = p.height;
        }
        Log.info('video size ' + this.videoW + 'x' + this.videoH);
      }
      this.durationMs = p.duration;
      const saved = this.savedPosition(name);
      this.positionMs = 0;
      if (saved > 500 && saved < this.durationMs - 800) {
        try {
          await p.seek(saved);
          this.positionMs = saved;
          this.showHint('从 ' + humanMs(saved) + ' 继续');
        } catch (e) {
          Log.warn('resume position failed');
        }
      }
      await this.ensureSession();
      await p.play();
      await this.ensureBackground();
      this.startTimer();
      if (this.softMode) {
        this.startSoftTimer();
      }
    } catch (e) {
      const err = e as BusinessError;
      this.playState = 'error';
      Log.warn('load failed ' + name + ' code=' + err.code + ' ' + err.message);
    }
    this.busy = false;
  }


  private async waitInitialized(p: media.AVPlayer): Promise<boolean> {
    const start: number = Date.now();
    while (Date.now() - start < 5000) {
      if (p.state === 'initialized') {
        return true;
      }
      if (p.state === 'error') {
        return false;
      }
      await this.delay(50);
    }
    return false;
  }

  private async toggle(): Promise<void> {
    const p = this.player;
    if (p === null) {
      if (this.selected.length > 0) {
        await this.loadAndPlay(this.selected);
      } else if (this.files.length > 0) {
        await this.loadAndPlay(this.files[0]);
      }
      return;
    }
    try {
      if (p.state === 'playing') {
        await p.pause();
        this.stopTimer();
        this.savePosition();
        this.showHint('已暂停');
      } else {
        if (p.state === 'completed' || p.state === 'stopped') {
          await p.seek(0);
          this.positionMs = 0;
        }
        await this.ensureSession();
        await p.play();
        await this.ensureBackground();
        this.startTimer();
        this.showHint('播放');
      }
    } catch (e) {
      Log.warn('toggle failed');
    }
  }

  private async seekTo(ms: number): Promise<void> {
    const p = this.player;
    if (p === null) {
      return;
    }
    try {
      await p.seek(Math.floor(ms));
      this.positionMs = ms;
    } catch (e) {
      Log.warn('seek failed');
    }
  }

  private savedPosition(name: string): number {
    for (let i = 0; i < this.positions.length; i++) {
      if (this.positions[i].name === name) {
        return this.positions[i].pos;
      }
    }
    return 0;
  }

  private savePosition(override: number = -1): void {
    const p = this.player;
    if (this.selected.length === 0) {
      return;
    }
    if (p === null && override < 0) {
      return;
    }
    let pos = override;
    if (pos < 0) {
      try {
        pos = p !== null ? p.currentTime : this.positionMs;
      } catch (e) {
        pos = this.positionMs;
      }
    }
    if (this.durationMs > 0 && pos > this.durationMs - 800) {
      return;
    }
    if (pos < 500) {
      return;
    }
    let found = false;
    for (let i = 0; i < this.positions.length; i++) {
      if (this.positions[i].name === this.selected) {
        this.positions[i].pos = pos;
        found = true;
        break;
      }
    }
    if (!found) {
      this.positions.push({ name: this.selected, pos: pos });
    }
    this.persistPositions();
  }

  private persistPositions(): void {
    let f = -1;
    try {
      f = fs.openSync(this.statePath(), fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC).fd;
      fs.writeSync(f, JSON.stringify(this.positions));
    } catch (e) {
      const err = e as BusinessError;
      Log.warn('position save failed ' + err.code + ' ' + err.message);
    } finally {
      if (f >= 0) {
        fs.closeSync(f);
      }
    }
  }

  private showHint(text: string): void {
    this.hintText = text;
    this.hintVisible = true;
    if (this.hintTimer >= 0) {
      clearTimeout(this.hintTimer);
    }
    this.hintTimer = setTimeout(() => {
      this.hintVisible = false;
      this.hintTimer = -1;
    }, 900);
  }

  private panSeekSpan(): number {
    const d = display.getDefaultDisplaySync();
    return this.fullscreen ? px2vp(d.height) : px2vp(d.width);
  }

  private panLevelSpan(): number {
    const d = display.getDefaultDisplaySync();
    return this.fullscreen ? px2vp(d.width) : px2vp(d.height) / 2;
  }

  private startPan(): void {
    this.panMode = '';
    this.panBasePos = this.positionMs;
    this.panBaseVolume = this.volumeLevel;
    this.panBaseBrightness = this.brightnessLevel;
    this.panPreview = this.positionMs;
  }

  private isLeftTouch(): boolean {
    const d = display.getDefaultDisplaySync();
    if (this.fullscreen) {
      return this.touchDownY < px2vp(d.height) / 2;
    }
    return this.touchDownX < px2vp(d.width) / 2;
  }

  private updatePan(dx: number, dy: number): void {
    const sx = Math.abs(this.fullscreen ? dy : dx);
    const sy = Math.abs(this.fullscreen ? dx : dy);
    if (this.panMode.length === 0) {
      if (sx < 4 && sy < 4) {
        return;
      }
      if (sx > sy) {
        this.panMode = 'seek';
      } else {
        this.panMode = this.isLeftTouch() ? 'brightness' : 'volume';
      }
    }
    if (this.panMode === 'seek') {
      const span = this.panSeekSpan();
      const delta = this.fullscreen ? dy : dx;
      const target = this.panBasePos + delta * this.durationMs / span;
      this.panPreview = Math.max(0, Math.min(this.durationMs, target));
      this.showHint(humanMs(this.panPreview) + ' / ' + humanMs(this.durationMs));
    } else {
      const span = this.panLevelSpan();
      const delta = -(this.fullscreen ? dx : dy) / span;
      if (this.panMode === 'volume') {
        this.setVolumeLevel(this.panBaseVolume + delta);
      } else {
        this.setBrightnessLevel(this.panBaseBrightness + delta);
      }
    }
  }

  private onTouchEvent(e: TouchEvent): void {
    if (e.touches.length === 0) {
      return;
    }
    const x = e.touches[0].windowX;
    const y = e.touches[0].windowY;
    if (e.type === TouchType.Down) {
      this.touchDownX = x;
      this.touchDownY = y;
      this.touchMoved = false;
      this.startPan();
    } else if (e.type === TouchType.Move) {
      const dx = x - this.touchDownX;
      const dy = y - this.touchDownY;
      if (!this.touchMoved && (Math.abs(dx) > 8 || Math.abs(dy) > 8)) {
        this.touchMoved = true;
      }
      if (this.touchMoved) {
        this.updatePan(dx, dy);
      }
    } else if (e.type === TouchType.Up) {
      if (this.touchMoved) {
        this.endPan();
      } else {
        const now = Date.now();
        if (now - this.lastTapAt < 320) {
          this.lastTapAt = 0;
          this.showHint(this.playState === 'playing' ? '暂停' : '播放');
          this.toggle();
        } else {
          this.lastTapAt = now;
          if (this.fullscreen) {
            if (this.showCtl) {
              clearTimeout(this.ctlTimer);
              this.showCtl = false;
            } else {
              this.pokeControls();
            }
          }
        }
      }
      this.touchMoved = false;
    }
  }

  private async endPan(): Promise<void> {
    const mode = this.panMode;
    this.panMode = '';
    if (mode === 'seek' && this.durationMs > 0) {
      await this.seekTo(this.panPreview);
      this.savePosition(this.panPreview);
    } else if (mode.length > 0) {
      this.savePosition();
    }
  }

  private async setVolumeLevel(level: number): Promise<void> {
    const v = Math.max(0, Math.min(1, level));
    this.volumeLevel = v;
    try {
      await audio.getAudioManager().setVolume(audio.AudioVolumeType.MEDIA, v);
    } catch (e) {
      Log.warn('volume set failed');
    }
    this.showHint('音量 ' + Math.round(v * 100) + '%');
  }

  private async setBrightnessLevel(level: number): Promise<void> {
    const v = Math.max(0.05, Math.min(1, level));
    this.brightnessLevel = v;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const win = await window.getLastWindow(ctx);
      await win.setWindowBrightness(v);
    } catch (e) {
      Log.warn('brightness set failed');
    }
    this.showHint('亮度 ' + Math.round(v * 100) + '%');
  }

  private indexOfSelected(): number {
    for (let i = 0; i < this.files.length; i++) {
      if (this.files[i] === this.selected) {
        return i;
      }
    }
    return -1;
  }

  private async next(): Promise<void> {
    if (this.files.length === 0) {
      return;
    }
    const i = this.indexOfSelected();
    const n = i < 0 ? 0 : (i + 1) % this.files.length;
    await this.loadAndPlay(this.files[n]);
  }

  private async prev(): Promise<void> {
    if (this.files.length === 0) {
      return;
    }
    const i = this.indexOfSelected();
    const n = i <= 0 ? this.files.length - 1 : i - 1;
    await this.loadAndPlay(this.files[n]);
  }

  private async importFiles(): Promise<void> {
    try {
      const opts: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
      opts.maxSelectNumber = 10;
      opts.fileSuffixFilters = ['.wav', '.mp3', '.m4a', '.flac', '.ogg', '.opus', '.aac', '.mp4', '.mkv', '.ts'];
      const vp: picker.DocumentViewPicker = new picker.DocumentViewPicker();
      const uris: string[] = await vp.select(opts);
      const dir = this.mediaDir();
      for (let i = 0; i < uris.length; i++) {
        const uri = uris[i];
        const segs = uri.split('/');
        let name = segs[segs.length - 1];
        if (name.length === 0) {
          name = 'picked_' + i;
        }
        const dst = dir + '/' + name;
        try {
          copyByFd(uri, dst);
        } catch (e) {
          try {
            fs.copyFileSync(uri, dst);
          } catch (e2) {
            Log.warn('import failed ' + name);
          }
        }
      }
      this.refreshFiles();
    } catch (e) {
      Log.info('picker cancelled');
    }
  }

  private isAudioOnly(name: string): boolean {
    return !isVideo(name);
  }

  build() {
    Column() {
      if (!this.fullscreen) {
      Row() {
        Column({ space: 2 }) {
          Text('媒体')
            .fontSize(28)
            .fontWeight(FontWeight.Bold)
            .fontColor('#F3F7FF')
          Text('本地音乐 · 后台播放')
            .fontSize(12)
            .fontColor('#7E8FA8')
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Button('导入')
          .fontSize(13)
          .height(34)
          .backgroundColor('#223047')
          .fontColor('#DCE7F7')
          .margin({ right: 8 })
          .onClick(() => {
            this.importFiles();
          })
        Button('刷新')
          .fontSize(13)
          .height(34)
          .backgroundColor('#223047')
          .fontColor('#DCE7F7')
          .onClick(() => {
            this.refreshFiles();
          })
      }
      .width('100%')
      }

      if (this.isVideoMode) {
        Stack() {
          Stack({ alignContent: Alignment.TopEnd }) {
            if (this.softMode) {
              if (this.softPixel !== null) {
                Image(this.softPixel)
                  .width('100%')
                  .height('100%')
                  .objectFit(this.fullscreen && this.fillMode ? ImageFit.Cover : ImageFit.Contain)
                  .backgroundColor('#000000')
              } else {
                Column()
                  .width('100%')
                  .height('100%')
                  .backgroundColor('#000000')
              }
            } else {
              XComponent({ id: 'videoSurface', type: 'surface', controller: this.xc })
                .width('100%')
                .height('100%')
                .backgroundColor('#000000')
                .onLoad(() => {
                  Log.info('surface ready id=' + this.xc.getXComponentSurfaceId());
                })
            }
            if (this.softMode) {
              Text('HEVC 软解')
                .fontSize(10)
                .fontColor('#CFE0FF')
                .backgroundColor('#B3223047')
                .borderRadius(6)
                .padding({ left: 6, right: 6, top: 3, bottom: 3 })
                .margin({ left: 8, bottom: 8 })
                .align(Alignment.BottomStart)
            }
          }
          .width(this.fullscreen ? this.boxW : '100%')
          .height(this.fullscreen ? this.boxH : 220)
          .rotate({ angle: this.fullscreen ? 90 : 0 })
          .borderRadius(this.fullscreen ? 0 : 12)
          .clip(true)

          Column()
            .width('100%')
            .height('100%')
            .onTouch((event: TouchEvent) => {
              this.onTouchEvent(event);
            })

          if (this.fullscreen && this.showCtl && !this.hintVisible) {
            Row() {
              Row({ space: 8 }) {
                Button(this.fillMode ? '完整画面' : '铺满')
                  .fontSize(12)
                  .height(38)
                  .backgroundColor('#CC223047')
                  .onClick(() => {
                    this.toggleFill();
                    this.pokeControls();
                  })
                Button('退出全屏')
                  .fontSize(12)
                  .height(38)
                  .backgroundColor('#CC223047')
                  .onClick(() => {
                    this.setFullscreen(false);
                  })
              }
              .padding({ left: 10, right: 10, top: 6, bottom: 6 })
              .backgroundColor('#66000000')
              .borderRadius(12)
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.End)
            .alignItems(VerticalAlign.Bottom)
            .padding({ right: 14, bottom: 20 })
            .hitTestBehavior(HitTestMode.Transparent)
          } else if (!this.fullscreen && !this.hintVisible) {
            Row() {
              Row({ space: 8 }) {
                Button(this.fillMode ? '全屏:铺满' : '全屏:完整')
                  .fontSize(11)
                  .height(34)
                  .backgroundColor('#B3223047')
                  .onClick(() => {
                    this.fillMode = !this.fillMode;
                  })
                Button('全屏')
                  .fontSize(11)
                  .height(34)
                  .backgroundColor('#B3223047')
                  .onClick(() => {
                    this.setFullscreen(true);
                  })
              }
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.End)
            .alignItems(VerticalAlign.Top)
            .padding({ top: 8, right: 8 })
            .hitTestBehavior(HitTestMode.Transparent)
          }

          if (this.hintVisible) {
            Text(this.hintText)
              .fontSize(16)
              .fontColor('#FFFFFF')
              .backgroundColor('#B3000000')
              .padding({ left: 18, right: 18, top: 10, bottom: 10 })
              .borderRadius(10)
              .align(Alignment.Center)
              .hitTestBehavior(HitTestMode.None)
          }
        }
        .width('100%')
        .height(this.fullscreen ? '100%' : 220)
        .alignContent(Alignment.Center)
        .clip(true)
        .margin({ top: this.fullscreen ? 0 : 12 })
      }

      if (!this.fullscreen) {
      Column({ space: 8 }) {
        Text(this.selected.length > 0 ? this.selected : '未选择曲目')
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor('#EAF1FB')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Row() {
          Text(humanMs(this.positionMs))
            .fontSize(11)
            .fontColor('#8FA3BD')
          Slider({
            value: this.positionMs,
            min: 0,
            max: this.durationMs > 0 ? this.durationMs : 1,
            step: 1,
            style: SliderStyle.OutSet
          })
            .layoutWeight(1)
            .onChange((value: number) => {
              this.seekTo(value);
            })
          Text(humanMs(this.durationMs))
            .fontSize(11)
            .fontColor('#8FA3BD')
        }
        .width('100%')

        Row({ space: 18 }) {
          Button('⏮')
            .fontSize(20)
            .width(64)
            .height(44)
            .backgroundColor('#1B2534')
            .fontColor('#DCE7F7')
            .onClick(() => {
              this.prev();
            })
          Button(this.playState === 'playing' ? '⏸' : '▶')
            .fontSize(22)
            .width(84)
            .height(48)
            .backgroundColor('#3D7BFF')
            .fontColor('#FFFFFF')
            .onClick(() => {
              this.toggle();
            })
          Button('⏭')
            .fontSize(20)
            .width(64)
            .height(44)
            .backgroundColor('#1B2534')
            .fontColor('#DCE7F7')
            .onClick(() => {
              this.next();
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)

        Text(this.playState + (this.bgInfo.length > 0 ? ' · ' + this.bgInfo : ''))
          .fontSize(11)
          .fontColor('#7E8FA8')
      }
      .width('100%')
      .padding(14)
      .margin({ top: 14 })
      .backgroundColor('#141A23')
      .borderRadius(14)

      Row() {
        Text('媒体库')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor('#DCE7F7')
          .layoutWeight(1)
        Text(this.files.length + ' 个文件')
          .fontSize(11)
          .fontColor('#7E8FA8')
      }
      .width('100%')
      .margin({ top: 16, bottom: 6 })

      List({ space: 4 }) {
        ForEach(this.files, (name: string) => {
          ListItem() {
            Row({ space: 8 }) {
              Text(extOf(name).toUpperCase())
                .fontSize(10)
                .fontColor('#93B4FF')
                .width(46)
              Text(name)
                .fontSize(13)
                .fontColor(name === this.selected ? '#FFFFFF' : '#D5E0EF')
                .layoutWeight(1)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(this.isAudioOnly(name) ? 'audio' : 'video')
                .fontSize(10)
                .fontColor('#6E8098')
            }
            .width('100%')
            .padding({ left: 10, right: 10, top: 10, bottom: 10 })
            .backgroundColor(name === this.selected ? '#1E2B40' : '#111720')
            .borderRadius(10)
            .onClick(() => {
              this.loadAndPlay(name);
            })
          }
        }, (name: string) => name)
      }
      .width('100%')
      .layoutWeight(1)

      Text('支持音频与 H264；HEVC 走应用内软解（实验）')
        .fontSize(10)
        .fontColor('#5E6E85')
        .width('100%')
        .margin({ top: 6 })
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: this.fullscreen ? 0 : 16, right: this.fullscreen ? 0 : 16, top: this.fullscreen ? 0 : 18, bottom: this.fullscreen ? 0 : 12 })
    .backgroundColor('#0B0F16')
  }
}

