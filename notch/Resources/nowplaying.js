// Now-playing helper. Runs under /usr/bin/osascript because since macOS 15.4 the private MediaRemote
// framework only answers Apple-signed programs. Reads and sends playback commands only.
//   osascript -l JavaScript nowplaying.js watch [script]
//       long-lived; prints a JSON line only when something changes:
//       {"type":"state", ...} | {"type":"state","empty":true} | {"type":"art","key","data"} | {"type":"unavailable"}
//       "script" skips MediaRemote and asks Music/Spotify (only if already running) through Apple events.
//   osascript -l JavaScript nowplaying.js send <command> <pid> [value]
//       sends one command, only if <pid> is still the app being shown. Prints "sent", "skipped" or "failed".
ObjC.import('Foundation');
ObjC.import('AppKit');

const IDS = { play: 0, pause: 1, toggle: 2, next: 4, previous: 5, repeat: 25, shuffle: 26, seek: 24 };
const OPTION = { seek: 'kMRMediaRemoteOptionPlaybackPosition', shuffle: 'kMRMediaRemoteOptionShuffleMode', repeat: 'kMRMediaRemoteOptionRepeatMode' };
const PLAYERS = { 'com.apple.Music': 'Music', 'com.spotify.client': 'Spotify' };

const nil = (x) => x === undefined || x === null || (typeof x.isNil === 'function' && x.isNil());
const str = (x) => (nil(x) ? null : ObjC.unwrap(x) || null);
const cls = (name) => $.NSClassFromString(name);
const pause = (s) => $.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(s));

function emit(object) {
  const line = $(JSON.stringify(object) + '\n').dataUsingEncoding($.NSUTF8StringEncoding);
  $.NSFileHandle.fileHandleWithStandardOutput.writeData(line);
}

function loadMediaRemote() {
  const bundle = $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework');
  return !nil(bundle) && bundle.load && !nil(cls('MRNowPlayingRequest'));
}

// ---- MediaRemote ----

function currentClient() {
  const path = cls('MRNowPlayingRequest').localNowPlayingPlayerPath;
  return nil(path) || nil(path.client) ? null : path.client;
}

function readRemote() {
  const R = cls('MRNowPlayingRequest');
  const client = currentClient();
  const item = R.localNowPlayingItem;
  if (!client || nil(item) || nil(item.nowPlayingInfo)) return null;
  const info = item.nowPlayingInfo;
  const get = (key) => info.objectForKey('kMRMediaRemoteNowPlayingInfo' + key);
  const text = (key) => str(get(key));
  const number = (key) => { const v = get(key); return nil(v) ? null : Number(ObjC.unwrap(v)); };
  const title = text('Title');
  if (!title) return null;
  const stamp = get('Timestamp');
  const state = {
    type: 'state', source: 'remote', title, artist: text('Artist'), album: text('Album'),
    duration: number('Duration'), elapsed: number('ElapsedTime'), rate: number('PlaybackRate'),
    timestamp: nil(stamp) ? null : Number(stamp.timeIntervalSince1970),
    playing: false,
    pid: Number(client.processIdentifier), bundle: str(client.bundleIdentifier),
    parent: str(client.parentApplicationBundleIdentifier), name: str(client.displayName),
    commands: [], shuffle: null, repeat: null,
    artKey: text('ArtworkIdentifier'),
  };
  // 1 is playing; 0 is "unknown", where the speed is the best clue.
  const playback = Number(R.localPlaybackState);
  state.playing = playback === 1 || (playback === 0 && state.rate > 0);
  const commands = R.localSupportedCommands;
  if (!nil(commands)) {
    for (let i = 0; i < Number(commands.count); i++) {
      const command = commands.objectAtIndex(i);
      if (!command.isEnabled) continue;
      const id = Number(command.command);
      state.commands.push(id);
      if (id !== IDS.shuffle && id !== IDS.repeat) continue;
      const options = command.options;
      if (nil(options)) continue;
      const key = id === IDS.shuffle ? 'shuffle' : 'repeat';
      const mode = options.objectForKey(id === IDS.shuffle ? 'kMRMediaRemoteCommandInfoShuffleMode' : 'kMRMediaRemoteCommandInfoRepeatMode');
      if (!nil(mode)) state[key] = Number(ObjC.unwrap(mode));
    }
    state.commands.sort((a, b) => a - b);
  }
  return state;
}

// Artwork is not in the info dictionary; it has to be asked for with a playback queue request.
function startArtworkRequest() {
  const request = cls('MRPlaybackQueueRequest').defaultPlaybackQueueRequestWithRange($.NSMakeRange(0, 1));
  request.setArtworkWidth(600);
  request.setArtworkHeight(600);
  const config = cls('MRNowPlayingControllerConfiguration').alloc.initWithDestination(cls('MRDestination').localDestination);
  config.setRequestPlaybackQueue(true);
  config.setPlaybackQueueRequest(request);
  const controller = cls('MRNowPlayingController').alloc.initWithConfiguration(config);
  controller.beginLoadingUpdates;
  return controller;
}

function artworkFrom(controller, title) {
  const response = controller.response;
  if (nil(response) || nil(response.playbackQueue)) return null;
  const items = response.playbackQueue.contentItems;
  if (nil(items) || Number(items.count) === 0) return null;
  const item = items.objectAtIndex(0);
  const info = item.nowPlayingInfo;
  const itemTitle = nil(info) ? null : str(info.objectForKey('kMRMediaRemoteNowPlayingInfoTitle'));
  if (itemTitle && itemTitle !== title) return null;
  const artwork = item.artwork;
  if (nil(artwork) || nil(artwork.imageData) || Number(artwork.imageData.length) === 0) return null;
  return str(artwork.imageData.base64EncodedStringWithOptions(0));
}

// ---- Music and Spotify through Apple events (fallback) ----

function runningPID(bundle) {
  const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier(bundle);
  return Number(apps.count) === 0 ? null : Number(apps.objectAtIndex(0).processIdentifier);
}

function readScript() {
  let paused = null;
  for (const bundle of Object.keys(PLAYERS)) {
    const pid = runningPID(bundle); // never talk to a player that is not running: that would launch it
    if (pid === null) continue;
    try {
      const app = Application(bundle);
      const playerState = app.playerState();
      if (playerState !== 'playing' && playerState !== 'paused') continue;
      const track = app.currentTrack;
      const spotify = bundle === 'com.spotify.client';
      const state = {
        type: 'state', source: 'script', title: track.name(), artist: track.artist() || null, album: track.album() || null,
        duration: spotify ? track.duration() / 1000 : track.duration(), elapsed: Math.round(app.playerPosition() * 10) / 10,
        rate: playerState === 'playing' ? 1 : 0, timestamp: Date.now() / 1000, playing: playerState === 'playing',
        pid, bundle, parent: null, name: PLAYERS[bundle], commands: [IDS.play, IDS.pause, IDS.toggle, IDS.next, IDS.previous, IDS.seek],
        shuffle: null, repeat: null, artKey: null,
      };
      if (state.playing) return state;
      paused = paused || state;
    } catch (error) { /* permission refused or the player is busy: show nothing for it */ }
  }
  return paused;
}

// ---- watch ----

// Position moves by itself while playing; only a jump (seek, restart) counts as a change.
function changed(old, now) {
  if (!old || !now) return old !== now;
  const strip = (s) => JSON.stringify(Object.assign({}, s, { elapsed: 0, timestamp: 0 }));
  if (strip(old) !== strip(now)) return true;
  if (now.source !== 'script') return old.elapsed !== now.elapsed || old.timestamp !== now.timestamp;
  const expected = old.elapsed + (old.playing ? now.timestamp - old.timestamp : 0);
  return Math.abs(now.elapsed - expected) > 1.5;
}

function watch(scriptOnly) {
  ObjC.bindFunction('getppid', ['int', []]);
  const parent = $.getppid();
  const pace = Math.min(5, Math.max(1, Number(ObjC.unwrap($.NSProcessInfo.processInfo.environment.objectForKey('RP_PACE'))) || 1));
  if (!scriptOnly && !loadMediaRemote()) { emit({ type: 'unavailable' }); $.exit(3); }
  let last; // undefined until the first report
  let art = null; // { key, controller, tries }
  while ($.getppid() === parent) {
    let state = null;
    try {
      state = scriptOnly ? readScript() : readRemote();
      if (last === undefined || changed(last, state)) {
        emit(state || { type: 'state', empty: true });
        last = state;
      }
      if (state && !scriptOnly) {
        const key = [state.pid, state.title, state.artist, state.album, state.artKey].join('\u001f');
        if (!art || art.key !== key) {
          if (art && art.controller) art.controller.endLoadingUpdates;
          art = { key, controller: startArtworkRequest(), tries: 0 };
        } else if (art.controller) {
          const data = artworkFrom(art.controller, state.title);
          if (data) emit({ type: 'art', title: state.title, pid: state.pid, data });
          // Browsers often publish artwork a few seconds late, so keep looking for a while.
          if (data || ++art.tries >= 8) { art.controller.endLoadingUpdates; art.controller = null; }
        }
      }
    } catch (error) {
      $.NSFileHandle.fileHandleWithStandardError.writeData($(String(error) + '\n').dataUsingEncoding($.NSUTF8StringEncoding));
      $.exit(1);
    }
    pause((state ? 1 : 2) * pace);
  }
}

// ---- send ----

function send(name, pid, value) {
  if (!(name in IDS) || !Number.isInteger(pid)) return 'failed';
  const player = Object.keys(PLAYERS).find((bundle) => runningPID(bundle) === pid);
  if (value !== null && !Number.isFinite(value)) return 'failed';
  if ($.NSProcessInfo.processInfo.environment.objectForKey('RP_SCRIPT').js === '1') {
    if (!player) return 'skipped';
    const app = Application(player);
    if (name === 'play') app.play();
    else if (name === 'pause') app.pause();
    else if (name === 'toggle') app.playpause();
    else if (name === 'next') app.nextTrack();
    else if (name === 'previous') app.previousTrack();
    else if (name === 'seek') app.playerPosition = value;
    else return 'failed';
    return 'sent';
  }
  if (!loadMediaRemote()) return 'failed';
  ObjC.bindFunction('MRMediaRemoteSendCommand', ['bool', ['int', 'id']]);
  const options = $.NSMutableDictionary.alloc.init;
  if (OPTION[name]) {
    if (value === null) return 'failed';
    options.setObjectForKey($.NSNumber.numberWithDouble(value), OPTION[name]);
    if (name !== 'seek') options.setObjectForKey($.NSNumber.numberWithInt(value), OPTION[name]);
  }
  // Checked last, right before sending: commands go to whatever is playing now.
  const client = currentClient();
  if (!client || Number(client.processIdentifier) !== pid) return 'skipped';
  const ok = $.MRMediaRemoteSendCommand(IDS[name], options);
  pause(0.2); // let the message leave before the process exits
  return ok ? 'sent' : 'failed';
}

function run(argv) {
  if (argv[0] === 'watch') { watch(argv[1] === 'script'); return; }
  if (argv[0] === 'send') return send(argv[1], Number(argv[2]), argv[3] === undefined ? null : Number(argv[3]));
  return 'usage: watch [script] | send <command> <pid> [value]';
}
