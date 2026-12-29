// What HELP explains, page by page, in the order of the list. Written from
// what the app and the box do: change it with them. [NAME] is a button or a
// setting as it is on the screen; test/help_test.dart fails when a page has a
// button or setting that no topic of that page names. A last text, or '' for the
// same one: END USER mode has the topic too.

import 'help_search.dart';

const _play = 'PLAYBACK';
const _edit = 'EDIT';
const _fx = 'FX';
const _colour = 'COLOUR';
const _pos = 'POSITIONS';
const _beam = 'BEAM';
const _groups = 'GROUPS';
const _patch = 'PATCH';
const _layout = 'LAYOUT';
const _matrix = 'MATRIX';
const _rdm = 'RDM';
const _files = 'OPTIONS: SHOW FILES';
const _conn = 'OPTIONS: CONNECTION';
const _box = 'OPTIONS: BOX & NODES';
const _out = 'OPTIONS: DMX OUTPUTS';
const _audio = 'OPTIONS: AUDIO';
const _iface = 'OPTIONS: INTERFACE';

const helpTopics = <HelpTopic>[
  // --- PLAYBACK -----------------------------------------------------------------
  HelpTopic(
      _play,
      'Start a light look',
      'Tap its tile. The tile turns green while the lights fade in, and yellow when the look is there. '
          'When a playback has more cues (the numbers at the bottom of the tile, like 1 / 4), each tap goes to the next one.',
      'tap tile playback cue next begin scene show aan',
      ''),
  HelpTopic(
      _play,
      'Stop a light look',
      'Hold its tile for about a second. Or tap [RELEASE] and then the tile. It fades out in the time set for its cue.',
      'hold tile end release turn off uit vasthouden stop playback scene',
      ''),
  HelpTopic(
      _play,
      'Stop everything',
      'Hold [RELEASE]: every playback that runs is released. Playbacks marked Background keep running.',
      'release all alles uit stop end of night closing reset sluiten',
      'Hold [RELEASE]: every playback that runs is released. Some can be set to stay on.'),
  HelpTopic(
      _play,
      'BLACKOUT',
      'Tap [BLACKOUT] and all lights go dark at once; the button lights up. The playbacks keep running, so a second tap '
          'brings the same light back.',
      'dark everything off all lights out nothing works no light alles donker uit geen licht',
      ''),
  HelpTopic(
      _play,
      'Master: all lights brighter or darker together',
      'The ring with a number, right of BLACKOUT: 0 is dark, 100 is full. Turn the mouse wheel over it (with Shift in small steps), '
          'or drag up or down on it. Double tap: back to 100. Below 100 it is orange. It works on everything the box sends, on every page, '
          'and only on how bright it is. When the box starts it is 100.',
      'grand master fader dimmer everything whole room dim all orange number circle percent alles tegelijk hele zaal dimmen helderheid oranje cirkel getal',
      ''),
  HelpTopic(
      _play,
      'The lights stay dark',
      'Look at these first: is [BLACKOUT] lit? Tap it. Is the ring next to it orange? Double tap it. Is the fader of the playback down? Push it up. Is a tile yellow or '
          'green? If none is, nothing is playing: tap one. Is the dot next to the logo red? Then the app has no connection to the box.',
      'no light nothing happens not working broken problem geen licht doet niets kapot',
      ''),
  HelpTopic(
      _play,
      'What the tile colours mean',
      'Dark blue: empty. Red: ready, not playing. Green: fading in. Yellow: playing. Orange: fading out. '
          'A stripe on top is the colour of its group.',
      'red green yellow orange blue status state rood groen geel oranje blauw betekenis',
      ''),
  HelpTopic(
      _play,
      'Faders: brightness',
      'The eight faders set the brightness of the eight playbacks in the darker row of tiles. A fader that is down keeps '
          'its playback dark.',
      'volume slider master lights brighter darker dim dimmer up down licht lampen helderder donkerder feller dimmen',
      ''),
  HelpTopic(
      _play,
      'Choose the row for the faders',
      'Turn the mouse wheel over the tiles, or slide three fingers up or down on a touch screen. The faders work on the darker row.',
      'other row next row rij kiezen wheel three fingers',
      ''),
  HelpTopic(
      _play,
      'The faders or knobs do nothing',
      'They work on the darker row of tiles only. Is your playback in another row? Move the darker row to it: '
          'with a mouse, turn the wheel over the tiles; on a touch screen, slide three fingers up or down over the tiles; '
          'on a touchpad, hold Ctrl and slide two fingers. The speed knob only does something for effects and for cues that follow each other.',
      'slider knob does not work not working nothing happens wrong row bar line broken move schuif schuiven knoppen werken niet werkt niet balk rij verkeerde',
      ''),
  HelpTopic(
      _play,
      'No DMX output: no lamp does anything',
      '1. Is the dot next to the logo green? Blue is this device without a box: nothing goes out. Red is no connection. '
          '2. Is the DMX cable in the box and in the first lamp, and do the lamps have power? '
          '3. Is [BLACKOUT] off and a playback on, with its fader up? '
          '4. In OPTIONS > DMX OUTPUTS, is XLR out on for the universe of the lamps? CHANNEL VIEW there shows if values go out. '
          '5. Do the values go out? Then check the address and mode of the lamps in PATCH.',
      'dmx signal output cable xlr nothing all lamps dead no light not working geen dmx signaal uitgang kabel geen licht lampen doen niets',
      '1. Is the dot next to the logo green? If not, the app is not connected to the box. '
          '2. Is the DMX cable in the box and in the first lamp, and do the lamps have power? '
          '3. Is [BLACKOUT] off and a playback on, with its fader up? '
          'Still nothing? Ask the person who set up the box.'),
  HelpTopic(
      _play,
      'Speed knob',
      'The round knob above a fader makes a chase or a moving effect faster or slower. Drag up or to the right for faster, '
          'down or to the left for slower. Double tap: normal speed again.',
      'tempo effect chase rotary normal double tap draaiknop',
      ''),
  HelpTopic(
      _play,
      'Mouse wheel on a fader or knob',
      'Hold the mouse over a fader or speed knob and turn the wheel: up is more, down is less, 5 % per click. With Shift held it is 1 %. '
          'A knob always stops at normal speed on its way past. Over the tiles the wheel moves the darker row instead.',
      'scroll scrolling slider fine small steps precise shift scrollen muiswiel schuif knop fijn nauwkeurig',
      ''),
  HelpTopic(
      _play,
      'FLASH',
      'Hold [FLASH] under a fader: that playback is on at full, also when its fader is down. Let go and it stops, unless it was already playing.',
      'full bump moment short kort even vol flits',
      ''),
  HelpTopic(
      _play,
      'PAGE: more playbacks',
      'A page has 64 tiles. The numbers next to [PAGE] go to another page; what plays on the other pages keeps playing. '
          '[+] opens an empty page, 10 at most.',
      'second next empty volgende tweede plus add',
      'A page has 64 tiles. The numbers next to [PAGE] go to another page; what plays on the other pages keeps playing.'),
  HelpTopic(
      _play,
      'PATCH and OPTIONS',
      '[PATCH] tells the box which lamps there are and at which address. [OPTIONS] has the show files, the connection, the outputs, the sound '
          'and how this app looks. With a PIN on the box, both ask for it.',
      'setup settings menu lamps instellingen menu pin'),
  HelpTopic(
      _play,
      'EDIT: change what a playback does',
      'Tap [EDIT], then the tile. Its cues open: which lamps, which colour, how fast. An empty tile starts a new playback. Tap [EDIT] again to leave it.',
      'make new look create program scene playback cue maken nieuw programmeren'),
  HelpTopic(
      _play,
      'RENAME: another name on a tile',
      'Tap [RENAME], then the tile, and type the name.',
      'title text label tekst'),
  HelpTopic(
      _play,
      'SWAP: move a tile',
      'Tap [SWAP], then the first tile, then the second: they trade places. The second one may be empty. Both stop if they were playing.',
      'order place exchange verplaatsen plek volgorde'),
  HelpTopic(
      _play,
      'PROPS: how a playback behaves',
      'Tap [PROPS], then the tile. Here you set what a tap does, the order of the cues, the group and colour, the brightness, the speed and the sound.',
      'properties settings options eigenschappen instellingen'),
  HelpTopic(
      _play,
      'PROPS: what a tap does (Go mode)',
      '[Go mode] go: each tap starts the next cue. Toggle: a second tap stops it. Flash: on only while you hold the tile. '
          'Solo: the same, and all other playbacks are dark meanwhile.',
      'toggle flash solo tap on off button hold aan uit knop vasthouden'),
  HelpTopic(
      _play,
      'PROPS: what comes after the last cue (Repeat)',
      '[Repeat] loop: from the last cue back to the first. Bounce: back and forth. Random: any cue. Off: it stays at the last cue; '
          'when the cues follow each other by themselves, it goes out after the last one.',
      'loop bounce random order again endless herhalen willekeurig opnieuw'),
  HelpTopic(
      _play,
      'PROPS: keep it on when everything is released (Background)',
      'With [Background] on, holding RELEASE does not stop this playback. Good for light that must always stay on.',
      'always on work light stay release all altijd aan blijven werklicht achtergrond'),
  HelpTopic(
      _play,
      'PROPS: light by itself after power-on (On at start)',
      'With [On at start] on, this playback starts by itself, fader full up, when the box gets power. All playbacks without it stay off then. '
          'If no playback has it, the box goes on with what was playing. After an update or a restart it always does. Not there for Flash and Solo.',
      'startup boot automatic power cut switch on begin morning opstarten stroom stroomuitval automatisch aan inschakelen'),
  HelpTopic(
      _play,
      'PROPS: only one at a time (Group)',
      '[Group] [Row]: starting this playback stops the others of its row that have Row too. A colour: starting it stops the others with that '
          'colour, on every page. The tile shows that colour. [None]: it stops nothing.',
      'exclusive only one colour stops other together exclusief een tegelijk kleur'),
  HelpTopic(
      _play,
      'PROPS: Tap more',
      'Choose a colour at Group, then [Tap more]: every tile you tap now joins that colour or leaves it. Tap PROPS when you are done.',
      'many several tiles group colour meer meerdere'),
  HelpTopic(
      _play,
      'PROPS: Intensity and Speed',
      '[Intensity] is the most light this playback gives when its fader is fully up. [Speed] makes it slower or faster, on top of the speed knob.',
      'maximum brightness limit too bright te fel maximaal tempo'),
  HelpTopic(
      _play,
      'PROPS: play along with the music (SOUND)',
      'Under [SOUND (new)]: [Listen to] beat follows the beat, level follows how loud it is. [Band] picks the low, middle or high tones. '
          '[Drives] go: the next cue on each beat or loud moment. Fader: the brightness follows. Speed: the speed follows. '
          'Reacts too little? Raise [Sensitivity]. The sound comes from the mic of the box.',
      'music beat bass react follow drum party disco muziek reageren maat dansen'),
  HelpTopic(
      _play,
      'MIC dot',
      'Green next to [MIC]: the box hears sound. Grey: it hears nothing. Tap it for the sound settings.',
      'hears sound green grey hoort niets muziek',
      'Green next to [MIC]: the box hears sound, for the playbacks that follow the music. Grey: it hears nothing.'),
  HelpTopic(
      _play,
      'The dot next to the logo',
      'Green: connected to the box. Blue: you work on this device, without a box, so no real lamps change. Orange: a screen or node is offline. '
          'Red: no connection. It pulses while the app is looking. Tap it to see the connection.',
      'connection status red green blue orange offline no connection dot bolletje stip rood blauw',
      'Green: connected to the box. Blue: this device works without a box, so no real lamps change. Orange: a screen or node is offline. Red: no connection. It pulses while the app is looking.'),
  HelpTopic(
      _play,
      'Full screen in the browser',
      'Tap the logo to use the whole screen, and again to go back.',
      'fullscreen bigger browser logo volledig scherm groter',
      ''),
  HelpTopic(
      _play,
      'A new version in the top bar',
      'On an Android tablet or phone a button can take the place of the logo when there is a new version. Tap it, and let Android install it.',
      'update install android tablet app nieuwe versie installeren'),
  HelpTopic(
      _play,
      'Buttons are grey: end user mode',
      'The app is in end user mode: you can play everything, but not change it. To get out, hold [OPTIONS] and type the PIN if it asks for one.',
      'locked greyed disabled not allowed can not edit unlock grijs vergrendeld geblokkeerd ontgrendelen beheerder',
      ''),
  HelpTopic(
      _play,
      'The app asks for a PIN',
      'The box is protected, so not everybody can change the show. [ENTER PIN]: type it and tap Ok. After 5 wrong tries the box waits 30 seconds. '
          'Forgotten? Ask the person who set up the box.',
      'forgot forgotten locked security vergeten beveiligd',
      ''),
  HelpTopic(
      _play,
      'The playbacks are locked',
      'Two lamps use the same DMX address. Open PATCH: their addresses are red. Give one of them another address and the playbacks work again.',
      'locked clash conflict overlap red address dubbel adres geblokkeerd',
      'Two lamps have the same address in the show, so nothing can be played. Ask the person who set up the box to solve it.'),

  // --- EDIT -----------------------------------------------------------------------
  HelpTopic(
      _edit,
      'Make a new light look',
      '1. Tap the lamps. 2. Push up In for brightness and pick a colour. 3. Tap [RECORD]. The real lamps show what you are making. '
          'Without [RECORD] nothing is kept.',
      'create first start how program scene cue nieuw maken eerste programmeren'),
  HelpTopic(
      _edit,
      'RECORD: keep what you made',
      '[RECORD] puts what you see in the chosen cue, in place of what was in it. No cue chosen? It makes the next one.',
      'store cue keep overwrite vastleggen opnemen overschrijven'),
  HelpTopic(
      _edit,
      'Change a cue that is there',
      'Tap the cue at the top, then [LOAD]. Change what you want and tap [RECORD]. The lamps of that cue have a red border.',
      'modify existing load red border bestaande'),
  HelpTopic(
      _edit,
      'The list of cues',
      'A cue is one step of the playback. Each tile shows its name or number, the delay, what comes after it and the fade. A red border: there is light in it. '
          '[ADD] makes an empty cue at the end, [REMOVE] deletes the chosen one at once.',
      'step scene steps stap stappen lijst add delete toevoegen'),
  HelpTopic(
      _edit,
      'RENAME a cue',
      'Tap the cue, then [RENAME].',
      'title text'),
  HelpTopic(
      _edit,
      'CONDITION: go to the next cue by itself',
      '[CONDITION] says what happens when a cue is there. [Halt]: it stays until you tap. [Follow]: the next cue starts at once. '
          '[Wait]: the next cue starts after the time you type. Use Follow or Wait for a chase.',
      'automatic chase loop auto next time seconds automatisch vanzelf looplicht volgende tijd'),
  HelpTopic(
      _edit,
      'FADE: how slowly the light changes',
      '[FADE] is the time a cue takes to come in, in seconds. 0 is at once. [Cue (s)] counts for everything; '
          '[Intensity], [Colour], [Position] and [Beam] can each have their own time. Empty: the time of the cue.',
      'slowly smooth time seconds transition soft langzaam zacht tijd seconden'),
  HelpTopic(
      _edit,
      'DELAY: wait before it starts',
      '[DELAY] is the time before the fade begins, in seconds. As with FADE, brightness, colour, position and beam can have their own.',
      'later wait time seconds vertraging wachten tijd'),
  HelpTopic(
      _edit,
      'CLEAR and CLEAR ALL',
      '[CLEAR] empties what you are making; the lamps stay chosen. [CLEAR ALL] also lets go of the lamps. The recorded cues stay as they are.',
      'empty reset start over undo leegmaken opnieuw beginnen'),
  HelpTopic(
      _edit,
      'Choose lamps',
      'Tap them, or slide over them. [ALL] takes every lamp. [ODD] and [EVEN] take every other one of what is chosen. [INV] takes the ones that were not chosen. '
          '‹ and › go one lamp at a time. The order of tapping counts for effects.',
      'select selection fixture odd even invert next previous kiezen selecteren allemaal'),
  HelpTopic(
      _edit,
      'FIXTURES and GROUPS',
      '[FIXTURES] shows single lamps, [GROUPS] the groups: one tap chooses all lamps of a group.',
      'together several at once samen meerdere tegelijk'),
  HelpTopic(
      _edit,
      'The faders',
      'Each fader is one thing the chosen lamps can do: In is brightness; R, G, B, W, A and UV are colours; Pan and Tilt aim it. '
          'No faders? Choose lamps first. [Fine] moves in very small steps.',
      'slider red green blue white amber in intensity value precise rood groen blauw wit precies'),
  HelpTopic(
      _edit,
      'Quick colours',
      'The ten coloured blocks give the chosen lamps that colour at once. The lamp also needs In up, or it stays dark.',
      'red blue green fast rood blauw snel'),
  HelpTopic(
      _edit,
      '⌂: moving lamps to the middle',
      '⌂ sets Pan and Tilt of the chosen lamps to the middle.',
      'home centre center reset moving head midden recht'),
  HelpTopic(
      _edit,
      'COLOUR, POSITION, BEAM and INTENSITY FX',
      '[COLOUR ›]: colours, palettes and effects. [POSITION ›]: where moving lamps point. [BEAM ›]: patterns, prism, strobe. '
          '[INTENSITY FX]: blinking and running light. A red outline: this look uses it.',
      'effect strobe gobo red outline more pages blink knipperen'),

  // --- FX ---------------------------------------------------------------------------
  HelpTopic(
      _fx,
      'Start and stop an effect',
      'Choose lamps, then tap an effect. Tap it again, or [NONE], to stop it. RECORD in EDIT keeps it in the cue.',
      'fx animation effect moving start stop none effect bewegend'),
  HelpTopic(
      _fx,
      'Size, Speed and Phase',
      '[Size]: how strong the effect is. [Speed]: how fast. [Phase]: how much each lamp runs behind the one before; at 0 they all do the same.',
      'wave together delay between lamps strength golf tegelijk sterkte verschil'),
  HelpTopic(
      _fx,
      'Direction',
      '[Direction] → runs through the lamps in the order you chose them, ← the other way, ↔ from the middle outwards. '
          'It shows when Phase is above 0.',
      'left right reverse order backwards links rechts andersom richting'),
  HelpTopic(
      _fx,
      'Brightness effects',
      '[SINE]: softly up and down. [RAMP]: slowly up, then off. [INV RAMP]: on, then slowly down. [SQUARE]: on and off. [CHASE]: one lamp at a time, a running light. '
          '[PULSE]: a short bright beat. [FLICKER]: like a bad lamp or a fire. [RANDOM]: any brightness.',
      'intensity fx blink strobe running light fire candle breathe knipperen looplicht vuur kaars'),
  HelpTopic(
      _fx,
      'Colour effects',
      '[RAINBOW]: through all colours. [STEPS]: jumps from colour to colour. [FADE]: flows from colour to colour. [SNAP]: hard changes. '
          '[PALETTE RUN]: the palette runs through the lamps. [FULL SINES]: red, green and blue waves. [FULL TWINKLE]: sparkles in colours. '
          '[WHITE FLICK]: white flashes. RANDOM, PULSE and FLICKER work on the colour.',
      'colour fx change colours automatically multi party rainbow strobe regenboog wisselende kleuren automatisch'),
  HelpTopic(
      _fx,
      'Depth and Fade',
      '[Depth]: how full the colours of a colour effect are; low is paler. [Fade]: how soft the steps are; 0 is a hard change.',
      'pale pastel soft hard steps zacht bleek'),
  HelpTopic(
      _fx,
      'Movement effects',
      'For lamps that can move: [CIRCLE], [EIGHT], [EIGHT V] (a standing eight), [SQUARE], [DIAMOND], [CROSS], [ZIGZAG]. [PAN]: left and right. [TILT]: up and down. '
          '[LIFT]: slowly one way, then back at once. [BURST]: from the middle outwards. [BALLYHOO]: wild searching. '
          '[STEPS 2], [STEPS 3], [STEPS 4]: jumps between points. [RANDOM]: anywhere. [Width] and [Height] make the figure wider or higher.',
      'position fx moving head circle dance sweep cirkel zwaaien zoeken'),
  HelpTopic(
      _fx,
      'Beam effects',
      '[STEPS 2], [STEPS 3], [STEPS 4]: through the slots of a wheel or prism. [RAMP]: slowly up, then back. '
          '[ZOOM CHASE]: wide and narrow. [FOCUS CHASE]: sharp and soft. [IRIS CHASE]: small and big. The lamp must have it.',
      'gobo zoom iris focus wheel wijd smal scherp'),

  // --- COLOUR -------------------------------------------------------------------------
  HelpTopic(
      _colour,
      'Give lamps a colour',
      'Choose the lamps in EDIT first, then turn the wheel or tap one of the ten coloured blocks. The faders set each colour of the lamp by hand.',
      'pick wheel red blue green white kiezen rood blauw wit'),
  HelpTopic(
      _colour,
      'C1, C2, C3 and EMPTY',
      'Three colours you can set: tap [C1], C2 or C3 and choose a colour. C1 is the colour of the lamps. Effects and some palettes use all three. '
          '[EMPTY] takes the colour out of the lit one.',
      'second third two colours tweede derde twee'),
  HelpTopic(
      _colour,
      'The two tabs',
      '[PALETTES & COLOUR FX]: a colour, a palette, or simple colour changes. [EFFECTS]: moving pictures, best on screens and long rows of lamps.',
      'tab page palettes effects'),
  HelpTopic(
      _colour,
      'Palettes',
      'A palette is a row of colours that is spread over the lamps. Tap one under [PALETTES] to use it, and again to take it away. '
          'ALL shows every one, SOUND the ones that follow the music, OWN the ones you made.',
      'colours multi several mix rainbow gradient pallete pallet palet meerdere kleuren regenboog'),
  HelpTopic(
      _colour,
      'Spread: how a palette is divided',
      '[PER GROUP]: each group gets the whole palette. [OVER ALL]: one palette over all chosen lamps. [SOLID]: all lamps the same colour.',
      'divide distribute same colour verdelen spreiden dezelfde'),
  HelpTopic(
      _colour,
      'Make your own palette',
      '[NEW] makes one, [EDIT] changes the chosen one of your own. Each line is a place (0 to 255), a colour code and how much UV. [Name] is its name. '
          '[ADD STOP] adds a colour, [X] takes one away, [PREVIEW] shows it. [DELETE] removes the palette.',
      'own custom create palette hex stop eigen palet maken'),
  HelpTopic(
      _colour,
      'Colour effects: which colours',
      '[Colours from] [PALETTE]: the effect takes the colours of the palette. [C1 C2 C3]: your own three. [Colours]: how many of them it uses. '
          'More about [COLOUR FX] is under FX.',
      'number of colours choose effect aantal'),
  HelpTopic(
      _colour,
      'COLOUR WHEEL and AUTO MATCH',
      'Some lamps have a wheel with fixed colours. Tap one to use it. With [AUTO MATCH] on, the lamp takes the colour nearest to the one you pick.',
      'fixed colours wheel closest nearest vaste kleuren kleurenwiel'),
  HelpTopic(
      _colour,
      'RESULT',
      'What the lamps really get now. Does it say that the intensity is 0? Then the lamp is dark: raise In in EDIT.',
      'check really output dark why controle'),
  HelpTopic(
      _colour,
      'EFFECTS tab',
      'Tap an effect to start it, tap it again or [NONE] to stop. Find one by typing in the search field, or show only 1 PIXEL (also good on one lamp), '
          '1D (a row), 2D (a screen), SOUND (follows the music) or [PALETTE] (uses a palette).',
      'animation pixel led strip wled moving picture filter animatie strip'),
  HelpTopic(
      _colour,
      'Set an effect',
      '[Speed] and [Intensity] are on most effects; the other faders and buttons ([Custom 1], [Custom 2], [Custom 3]) differ per effect and have its own names. '
          'With [use LAYOUT positions] on, the picture runs over the places the lamps have in LAYOUT.',
      'adjust control layout positions aanpassen'),
  HelpTopic(
      _colour,
      'Text on a screen',
      'Choose the effect Scrolling Text, then tap TEXT and type it. Empty shows the date and the time; #TIME and #DATE put them in your text.',
      'scrolling message words letters clock date time tekst bericht klok lopende'),

  // --- POSITIONS ------------------------------------------------------------------------
  HelpTopic(
      _pos,
      'Aim moving lamps',
      'Drag in the square under [AIM], or use the faders: [Pan] is left and right, [Tilt] is up and down. [Fine], and the two fine faders, move very little.',
      'point direction moving head left right up down richten mikken links rechts omhoog'),
  HelpTopic(
      _pos,
      'CENTRE, FLIP and SPREAD',
      '[CENTRE]: to the middle. [FLIP]: left becomes right. [SPREAD]: fans the lamps out; tap again for more.',
      'middle mirror fan wide midden spiegelen waaier'),
  HelpTopic(
      _pos,
      'Keep a position',
      'Tap [STORE], then a tile under [STORED POSITIONS]. A tile that is in use is replaced.',
      'save aim preset bewaren'),
  HelpTopic(
      _pos,
      'Use a stored position',
      'Tap its tile. The button at the top right says how: [WITH FIXTURES] moves the lamps it was stored with. [VALUE] sends all chosen lamps to the first stored aim. '
          '[BY ORDER] gives the stored aims to the chosen lamps, in the order you chose them.',
      'recall apply preset gebruiken oproepen'),
  HelpTopic(
      _pos,
      'RENAME, SWAP and DELETE a position',
      'Tap [RENAME] or [DELETE], then the tile. [SWAP]: then two tiles, they trade places.',
      'remove order wisselen'),
  HelpTopic(
      _pos,
      'How fast a lamp moves there',
      'Lamps with their own motor speed have a [Speed] or [Time] fader. How fast it goes, and which way is faster, depends on the lamp.',
      'motor slow quiet langzaam motor'),
  HelpTopic(
      _pos,
      'POSITION FX',
      'Movement that goes on by itself, around where the lamps point. [Direction]: [CW] is clockwise, [CCW] the other way. '
          '[Steps] [HARD] jumps, [SMOOTH] glides between the points of the STEPS effects.',
      'movement effect circle clockwise cirkel klok mee'),

  // --- BEAM -----------------------------------------------------------------------------
  HelpTopic(
      _beam,
      'Patterns, prism, strobe',
      'Tap what you want: [GOBO WHEEL] and [GOBO WHEEL 2] are patterns, [COLOUR WHEEL] and [COLOUR WHEEL 2] fixed colours, [PRISM] multiplies the beam, [SHUTTER] opens, closes or strobes, '
          '[FROST] makes it soft, [EFFECTS WHEEL] is special to the lamp. You only see what the chosen lamps have.',
      'gobo pattern strobe picture shape flash patroon stroboscoop knipperen plaatje vorm'),
  HelpTopic(
      _beam,
      'The faders in BEAM',
      'Everything else the lamp can do, such as zoom, focus and iris.',
      'zoom focus iris sharp wide narrow scherp breed smal'),
  HelpTopic(
      _beam,
      'BEAM FX',
      'Steps through patterns or colours by itself. [Steps through]: [GOBO], [WHEEL] (colours) or [PRISM]. Hold the slots above to choose which ones it uses.',
      'automatic change pattern automatisch wisselen'),

  // --- GROUPS ---------------------------------------------------------------------------
  HelpTopic(
      _groups,
      'Make a group',
      'Open it with GROUPS in PATCH. Tap the lamps below, in the order effects should run. Tap [STORE], then a tile under [GROUPS].',
      'together create several lamps samen maken meerdere'),
  HelpTopic(
      _groups,
      'Change a group',
      'Tap the group: its lamps light up below. Tap lamps to add or take away, then [STORE] and the same tile.',
      'add remove lamp edit toevoegen'),
  HelpTopic(
      _groups,
      'RENAME, SWAP and DELETE a group',
      'Tap [RENAME] or [DELETE], then the group. [SWAP]: then two groups, they trade places. The lamps themselves stay.',
      'remove order wisselen'),

  // --- PATCH ----------------------------------------------------------------------------
  HelpTopic(
      _patch,
      'Add a lamp',
      '1. Open PATCH and tap an empty tile, or slide over more for several the same. 2. [PERSONALITY]: choose the maker, model and mode. '
          '3. [ADDRESS]: the number that is on the lamp itself. The mode must be the same as on the lamp too.',
      'new fixture add install connect dmx nieuwe toevoegen aansluiten'),
  HelpTopic(
      _patch,
      'PERSONALITY: which lamp it is',
      'The library: pick the letter, then [Manufacturer], [Model] and [Mode]. Tap Ok to use it. The mode says how many channels the lamp uses; '
          'the lamp shows its own mode in its menu.',
      'library fixture type brand model channels merk soort bibliotheek kanalen'),
  HelpTopic(
      _patch,
      'My lamp is not in the library',
      'Get its GDTF file, for example from the maker, and use [IMPORT GDTF] in [PERSONALITY]. [REMOVE] there takes a type out of the library '
          'of the box and of every app; it asks for a second tap.',
      'missing unknown import gdtf download file ontbreekt niet gevonden onbekend'),
  HelpTopic(
      _patch,
      'ADDRESS: the DMX number',
      '[Universe] is the DMX line (1 to 4), [Address (1-512)] the first channel. With more lamps chosen, each next one follows after the one before. '
          'The lamp itself must be set to the same number.',
      'start address dmx channel universe number adres nummer kanaal'),
  HelpTopic(
      _patch,
      'A red address',
      'Two lamps use the same channels, and the playbacks are locked until it is solved. Give one of them another ADDRESS.',
      'clash conflict overlap locked double dubbel overlappen rood'),
  HelpTopic(
      _patch,
      'The wrong lamp reacts, or none',
      'Check that the address and the mode in PATCH are the same as on the lamp, that the DMX cable is in, and that its universe is on in OPTIONS > DMX OUTPUTS.',
      'does not respond nothing strange wrong colours reageert niet vreemd verkeerde'),
  HelpTopic(
      _patch,
      'RENAME and CLEAR a lamp',
      '[RENAME] gives the chosen lamps a name. [CLEAR] takes them out of the patch at once.',
      'remove title'),
  HelpTopic(
      _patch,
      'Choose lamps and pages',
      'Tap a lamp or slide over several. [DESELECT ALL] lets go of them. The numbers next to [PAGE] show more tiles.',
      'select selection next kiezen selecteren'),
  HelpTopic(
      _patch,
      'INVERT and SWAP PAN/TILT',
      'For moving lamps that hang another way. [INVERT PAN]: left becomes right. [INVERT TILT]: up becomes down. [SWAP PAN/TILT]: the two trade places.',
      'mirror upside down wrong direction moves reverse verkeerde kant ondersteboven omgekeerd'),
  HelpTopic(
      _patch,
      'VIRTUAL DIMMER',
      'For lamps without a dimmer channel: the brightness then works through the colours. It is on by itself when a lamp has no dimmer.',
      'no dimmer brightness does not work geen dimmer'),
  HelpTopic(
      _patch,
      'COLOUR MIX: white and amber',
      '[White] says how a lamp uses its white light. [Accurate]: white in place of red, green and blue. [Brighter]: white on top of them. [Off]: only when you ask for white. '
          '[Amber]: amber light joins in with orange colours.',
      'white led rgbw warm wit oranje'),
  HelpTopic(
      _patch,
      'CALIBRATE: make lamps look the same',
      '[CALIBRATE] turns single colours of a lamp down, in percent, so it matches the others. [Reset] sets all back to 100.',
      'match different colour equal same verschil gelijk kleurverschil'),
  HelpTopic(
      _patch,
      'More pages: LAYOUT, MATRIX, GROUPS and RDM',
      '[LAYOUT]: where the lamps are in the room. [MATRIX]: LED screens and strips. [GROUPS]: lamps that belong together. '
          '[RDM]: set addresses from here, for lamps that can do that.',
      'where find waar vinden'),

  // --- LAYOUT ---------------------------------------------------------------------------
  HelpTopic(
      _layout,
      'What LAYOUT is for',
      'Here you put the lamps where they are in the room, so an effect runs over them as one picture. It does not change addresses or playbacks. Not needed for simple looks.',
      'map room place plattegrond ruimte zaal plek'),
  HelpTopic(
      _layout,
      'Place the lamps',
      'Drag them from [NOT PLACED] onto the grid, and drag to move them. [AUTO ROW], [AUTO BLOCK] and [AUTO CIRCLE] place the chosen lamps for you. '
          '[REMOVE] takes them off the grid; [DESELECT ALL] lets go of them.',
      'drag position arrange automatic slepen plaatsen neerzetten'),
  HelpTopic(
      _layout,
      'ROTATE and FLIP',
      '[ROTATE] turns the chosen ones a quarter. [FLIP] mirrors them, for a bar or screen that hangs the other way round.',
      'turn mirror draaien spiegelen'),
  HelpTopic(
      _layout,
      'Size: SCREEN and ZOOM',
      'SCREEN 1:1 to 1:8 sets how big a LED screen is next to the lamps. [ZOOM +] and [ZOOM -] only change how you see the grid.',
      'scale bigger smaller groter kleiner schaal'),

  // --- MATRIX ---------------------------------------------------------------------------
  HelpTopic(
      _matrix,
      'Set up a LED screen or strip',
      'A screen hangs on a node: a small box on the network. [ADD] makes a [MATRIX], [OPEN] sets it up: outputs, panels, test, segments. '
          '[NEXT] goes on to the next tab, [DONE] ends. After PATCH AS it plays like any lamp.',
      'pixel led wall panel strip new ledwand paneel nieuw'),
  HelpTopic(
      _matrix,
      'RENAME, REMOVE and IDENTIFY',
      'In the list [MATRICES]: tap one, then [RENAME] or [REMOVE]. [IDENTIFY] flashes the screen, so you know which one it is.',
      'which one flash welke knipperen'),
  HelpTopic(
      _matrix,
      'OUTPUTS: the LED wires',
      '[NODE]: which node the screen is on. [ADD OUTPUT] for each wire, 4 at most; [REMOVE] takes one away. [GPIO] is the pin on the node, [LED TYPE] the chip of the strip, '
          '[PIXELS] how many LEDs are on it. [Clock GPIO] is only for strips with a clock wire.',
      'pin wire chip ws2812 number of leds draad aansluiten aantal'),
  HelpTopic(
      _matrix,
      'Red and green are swapped (ORDER)',
      'Change [ORDER] in [OUTPUTS] until the colours are right. The order of the letters is the order in which the strip wants its colours.',
      'wrong colours rgb grb verkeerde kleuren'),
  HelpTopic(
      _matrix,
      'White on a screen',
      'For strips with white LEDs. [White] [MANUAL]: only when you ask for it. [BRIGHTER] and [DUAL]: white on top of the colours. [ACCURATE]: white in place of them. [MAX]: as much white as the brightest colour.',
      'rgbw warm white wit'),
  HelpTopic(
      _matrix,
      'Power limit',
      'Keeps the screen within what the power supply can give: it dims by itself when it would use more. Type the mA for one LED and the total mA of the supply. Set it before you use full white.',
      'current supply ampere ma flicker overload voeding stroom overbelast'),
  HelpTopic(
      _matrix,
      'Brightness and Gamma of a screen',
      '[Brightness] is the most light this screen gives. [Gamma] makes dark colours look right on LEDs; leave it on.',
      'too bright pale te fel bleek'),
  HelpTopic(
      _matrix,
      'Art-Net in: pictures from a computer',
      'With [Art-Net in] the screen shows what a program on a computer sends, from the universe you set. While nothing comes in, it follows the box.',
      'video resolume madrix ddp stream computer beeld'),
  HelpTopic(
      _matrix,
      'PANELS: how the screen is built',
      '[Panel size] is the number of LEDs of one panel; [Panels] says how many there are across and down. [First LED]: the corner where the wire starts. '
          '[Serpentine]: each next row runs back. [Vertical]: the wire goes in columns.',
      'corner zigzag wiring rows columns hoek bedrading rijen kolommen'),
  HelpTopic(
      _matrix,
      'Custom map and Gaps',
      'For a screen with an odd shape. [Custom map]: [IMPORT LEDMAP] takes a ledmap.json file. [Gaps]: [IMPORT GAPS] says where there is no LED. [REMOVE] takes them away.',
      'ledmap shape holes import vorm gaten'),
  HelpTopic(
      _matrix,
      'TEST: is it wired right?',
      '[TEST] on the screen itself. [DATA ORDER]: one LED after the other. [CORNERS]: red, green, blue and white in the four corners. [PANEL NUMBERS]: the panels one by one. '
          'Not the same as in the app? Change [PANELS]. [OFF] when you are done.',
      'order wrong picture mirrored check testen beeld klopt niet gespiegeld'),
  HelpTopic(
      _matrix,
      'SEGMENTS: parts of a screen',
      'Each part can have its own look. In [SEGMENTS]: [DRAW], then drag on the picture; [ADD] a new one; [SPLIT 2] and [SPLIT 4] cut it up; [REMOVE]. '
          '[Name] is its name, [On] shows it, [Freeze] stops the picture. [X from / to] and [Y from / to] are its edges.',
      'part zone divide area deel verdelen stuk'),
  HelpTopic(
      _matrix,
      'Settings of a segment',
      '[Grouping]: this many LEDs act as one. [Spacing]: this many stay dark in between. [Offset]: moves the start. [Reverse]: the other way round. '
          '[Mirror]: both halves the same. [Transpose]: turns rows into columns. [1D effects] says how a row effect fills a screen.',
      'pixels bar arc corner pinwheel mirror flip spiegelen omdraaien'),
  HelpTopic(
      _matrix,
      'PREVIEW',
      '[PREVIEW] shows what the screen shows now, when its node is on.',
      'live view see bekijken voorbeeld'),
  HelpTopic(
      _matrix,
      'PATCH AS: use the screen in the show',
      '[PATCH AS] puts the screen on the PATCH grid. [ONE TILE]: the whole screen is one lamp. [ONE TILE PER SEGMENT]: each part is its own lamp. '
          '[First slot] is the first tile, [In layout] puts it in LAYOUT too. [APPLY] does it, [TAKE OFF] takes it off again.',
      'tile grid show use gebruiken'),

  // --- RDM ------------------------------------------------------------------------------
  HelpTopic(
      _rdm,
      'Find lamps with RDM',
      '[FIND] looks for the lamps on the DMX cable that can answer. Nothing found? Many lamps have no RDM, and a DMX splitter must be able to pass it on. '
          '[FORGET MISSING] takes lamps that no longer answer off the list.',
      'search detect none found zoeken niet gevonden'),
  HelpTopic(
      _rdm,
      'Which lamp is which',
      'Tap a lamp in the list: the real one flashes. Then tap its tile under [PATCH GRID] to link the two. [WALK] goes on to the next lamp each time. [IDENTIFY] starts or stops the flashing.',
      'identify flash link tile knipperen koppelen'),
  HelpTopic(
      _rdm,
      'Set the lamps from here',
      '[APPLY PATCH] sends the address and mode of its tile to every linked lamp. [ADDRESS] and [MODE] set only the chosen one.',
      'remote address change without ladder adres op afstand'),
  HelpTopic(
      _rdm,
      'SETTINGS of a lamp',
      '[SETTINGS] shows what the chosen lamp tells about itself, such as its hours, and what you can set. [SET] sends a value. [READ AGAIN] asks the lamp again.',
      'hours temperature info uren temperatuur'),
  HelpTopic(
      _rdm,
      'Add a lamp that RDM found',
      'Tap the lamp in the list, then an empty tile. The app says which type the tile becomes; Ok takes it, [Other type] picks another one from the library.',
      'new patch model mode different type nieuw toevoegen ander soort'),

  // --- OPTIONS --------------------------------------------------------------------------
  HelpTopic(
      _files,
      'Is my show saved?',
      'The box keeps the show by itself, 2 seconds after each change, also when the power goes off. [SAVE] writes it to its file, so you can go back to it with OPEN. '
          '[LOADED NOW] shows which show is in use.',
      'automatic lost power autosave kwijt stroom automatisch'),
  HelpTopic(
      _files,
      'Open another show',
      'Tap a show under [SHOW FILES] and then [OPEN], or double tap it. It takes the place of the show that is open now; save that one first if you changed it.',
      'switch change load wisselen andere'),
  HelpTopic(
      _files,
      'NEW, SAVE AS, RENAME and REMOVE a show',
      '[NEW] starts an empty show in place of this one: save first. [SAVE AS] keeps a copy under another name. [RENAME] changes the name of the chosen file, [REMOVE] deletes it at once.',
      'copy empty create kopie leeg aanmaken'),
  HelpTopic(
      _files,
      'EXPORT and IMPORT one show',
      '[EXPORT] saves the open show as a file on this device. [IMPORT] opens such a file, or a .show from the Classic app or an LPU, in place of the open show.',
      'file send usb computer transfer share bestand delen overzetten'),
  HelpTopic(
      _files,
      'BACKUP and RESTORE everything',
      '[BACKUP] saves one file with every show and the settings. [RESTORE] puts such a file back, over what is there now. Make a backup before big changes.',
      'safety copy all security kopie veilig terugzetten alles'),
  HelpTopic(
      _files,
      'SYNCED SHOWS',
      '[SYNCED SHOWS (INTERNET)] are ready-made shows, by place. Tap one, then OPEN. It needs internet once; after that it is also a file on the box.',
      'internet download online github cloud downloaden'),
  HelpTopic(
      _conn,
      'Connect to the box',
      'In [CONNECTION], tap the box in the list and then [CONNECT]. Not in the list? [FIND] looks again, and with [ADDRESS] you type its IP address. '
          'This device must be on the same network. Some Android phones have [PICK], their own list.',
      'can not find box ip search wifi kan box niet vinden zoeken'),
  HelpTopic(
      _conn,
      'No connection',
      'Is the box on? Is this device on the same network as the box, and not on mobile data? Then tap [FIND]. The lights that are on stay on: the box plays by itself.',
      'offline red lost broken disconnected no answer geen verbinding weg rood'),
  HelpTopic(
      _conn,
      'Work without a box',
      '[DISCONNECT] goes to [THIS DEVICE]: you can make a show without a box and without lamps. Later you send it to a box.',
      'offline home prepare thuis voorbereiden zonder'),
  HelpTopic(
      _conn,
      'KEEP BOX SHOW or SEND MY SHOW?',
      'You see this when the show on this device is not the one on the box. [KEEP BOX SHOW] uses the show of the box. [SEND MY SHOW] puts yours on the box; '
          'the show of the box is saved there first. [CANCEL] stays on this device.',
      'different two shows which question verschil welke vraag'),
  HelpTopic(
      _conn,
      'The page with only an address',
      'You see this when the app has no box yet. Type the [Address] of the box and tap [CONNECT], or use [FIND]. [STOP] stops trying.',
      'start first ip web browser eerste'),
  HelpTopic(
      _box,
      'Name and network of the box',
      '[DEVICE NAME] is the name others see. [IP ADDRESS]: [DHCP] lets the network give an address, which is best for most places; a fixed one works after [RESTART]. '
          'A wrong fixed address makes the box hard to reach.',
      'fixed static ip dhcp vast adres'),
  HelpTopic(
      _box,
      'IDENTIFY and RESTART the box',
      '[IDENTIFY] blinks the dot by the logo in every app that is on this box. [RESTART] starts the box again: the lights go out for a moment and what was playing comes back.',
      'reboot which box blink opnieuw opstarten herstarten'),
  HelpTopic(
      _box,
      'New versions for the box',
      '[Automatic updates] [FULL RELEASES]: the box looks for a new version each time it starts, and installs it; the lights may stop for a few minutes. [OFF]: only by hand. '
          '[UPDATE] and [WEB APP] take a file from this device.',
      'firmware upgrade software install installeren'),
  HelpTopic(
      _box,
      'PALETTE TIMER',
      '[PALETTE TIMER]: how many seconds the palette Random Cycle waits before it changes its colours.',
      'random cycle seconds willekeurig seconden'),
  HelpTopic(
      _box,
      'NODES: the boxes behind LED screens',
      'The dot of a node: green is good, orange is not used by a matrix, red is offline. [IDENTIFY] flashes its LEDs, [RENAME] names it, [UPDATE] puts a file with new software on it. '
          '[FORGET] takes an offline one off the list. [NEW NODE] opens the page that prepares a new one over USB.',
      'screen offline esp32 pixel node dot scherm doet niets'),
  HelpTopic(
      _out,
      'Which outputs are on',
      'In [DMX OUTPUTS], choose a universe: a line of 512 channels. [XLR out] is the DMX plug on the box. [Art-Net] and [sACN] send it over the network. '
          'No light from any lamp? See if its universe is on here.',
      'dmx cable plug network no light kabel stekker uitgang geen licht'),
  HelpTopic(
      _out,
      'Art-Net and sACN settings',
      '[Universe] is the number on the network; it must be the same on the device that listens. [BROADCAST] sends to everything, [UNICAST] to one IP address, which is better on a busy network.',
      'artnet ip wireless number nummer draadloos'),
  HelpTopic(
      _out,
      'Frame rate',
      '[Frame rate]: how many times a second the lamps get new values. Lamps that flicker or act strangely may do better at 30.',
      'fps flicker jerky haperen knipperen schokken'),
  HelpTopic(
      _out,
      'DMX INPUT: a desk or computer plays along',
      '[DMX INPUT] lets another desk run the playbacks. [Source]: Art-Net, sACN or [OFF]. [ADD CHANNEL] adds a line: the [Channel], what it does and for which playback ([PB]). '
          'A button counts as pressed above half. [X] removes the line.',
      'controller midi external console fader remote lichttafel mengtafel extern'),
  HelpTopic(
      _out,
      'CHANNEL VIEW',
      'All 512 channels of the universe as they go out now. Handy to see if a lamp gets a value.',
      'monitor values check dmx waarden controleren'),
  HelpTopic(
      _audio,
      'The lights do not react to the music',
      'Look at [LEVEL] and [BEAT] in [AUDIO]: do they move? If not, set [Source] to [MIC] and [Gain] higher. If they do, look at Sensitivity in PROPS of the playback. '
          'The mic is in the box, not in this device. [LINE-IN] is not there yet.',
      'no reaction sound mic deaf reageert niet muziek'),
  HelpTopic(
      _audio,
      'Loud or quiet rooms',
      '[AGC] adapts to how loud it is: [NORMAL] suits most places, [VIVID] reacts faster, [LAZY] slower, [OFF] uses only Gain. '
          '[Squelch]: sound below this counts as silence; raise it when the lights react to noise.',
      'volume noise automatic gain hard zacht ruis lawaai'),
  HelpTopic(
      _audio,
      'Scaling and Limiter',
      '[Scaling] says how strongly soft tones show next to loud ones: [NONE], [LOG], [LINEAR] or [SQUARE ROOT]. [Limiter] makes the bars calmer: [Rise] and [Fall] are how fast they may go up and down.',
      'bars smooth calm spectrum rustiger balken'),
  HelpTopic(
      _audio,
      'To nodes',
      'With [To nodes] on, the LED screens react to the mic of the box too.',
      'screens react matrix scherm reageren'),
  HelpTopic(
      _iface,
      'END USER mode: safe for everybody',
      '[Mode] [END USER]: people can play the show but not change it; those buttons are grey. [DEVELOPER]: everything works. '
          'It counts for this device only, until the app is closed: [Start in] says how it opens. To get out: hold OPTIONS on the PLAYBACK page.',
      'lock protect staff safe kids vergrendelen personeel beveiligen'),
  HelpTopic(
      _iface,
      'Start in: the mode when the app opens',
      '[Start in] [DEVELOPER] or [END USER]: the app always opens in that mode, also when somebody left it in the other one. '
          'It counts for this device only, from the next time the app or web page is opened.',
      'startup always end user forget begin opstarten altijd vergeten modus openen'),
  HelpTopic(
      _iface,
      'PIN: who may change the show',
      '[SET PIN] protects the box: changing the show or the settings then asks for it. Playing never does. [CHANGE PIN] sets another one; empty means no PIN. 12 characters at most.',
      'security protect code lock beveiligen'),
  HelpTopic(
      _iface,
      'Button colour',
      'How PLAYBACK shows the colour of a group: [STRIPE] on top of the tile, or [FULL COLOUR] over the whole tile. Counts for this device only.',
      'look tile stripe full uiterlijk streep'),
  HelpTopic(
      _iface,
      'App updates',
      '[App updates] [FULL RELEASES]: this app looks for a new version by itself. On Windows it is in use after the next start; Android asks you to install it. [OFF]: it does not look.',
      'version install software upgrade installeren'),
];

final helpIndex = HelpIndex(helpTopics);

/// END USER mode: only what end users can do, in the words for them.
final userTopics = [
  for (final t in helpTopics)
    if (t.user case final u?) HelpTopic(t.page, t.title, u.isEmpty ? t.text : u, t.words)
];
final userIndex = HelpIndex(userTopics);
