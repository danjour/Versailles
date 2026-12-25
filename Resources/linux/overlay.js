// What Versailles shows over the windows on Hyprland: the pill, the questions, the answer, the bar to speak or type, the marks of
// where it acts, and the icon of the tray. It does what `ui.js` does inside GNOME, as a program of its own: it only shows and
// tells what the person did, and what each thing means is decided by the program that started it (`LinuxOverlay.swift`).
import Cairo from 'cairo';
import Gdk from 'gi://Gdk?version=4.0';
import Gio from 'gi://Gio';
import GioUnix from 'gi://GioUnix';
import GLib from 'gi://GLib';
import Gtk from 'gi://Gtk?version=4.0';
import Layer from 'gi://Gtk4LayerShell?version=1.0';
import Pango from 'gi://Pango';
import {exit} from 'system';

// As in `WindowsOverlay.stateCode`.
const IDLE = 0, LISTENING = 1, THINKING = 2, ACTING = 3, ASKING = 4, SPEAKING = 5, INTERRUPTED = 6, FAILED = 7;
const STATES = [
    ['Pronto', 'Ready'], ['Ouvindo', 'Listening', 'audio-input-microphone-symbolic'],
    ['Pensando', 'Thinking', 'content-loading-symbolic'], ['Agindo', 'Working'],
    ['Confirmação', 'Confirmation', 'security-high-symbolic'], ['Falando', 'Speaking', 'audio-volume-high-symbolic'],
    ['Interrompido', 'Interrupted', 'media-playback-pause-symbolic'], ['Erro', 'Error', 'dialog-warning-symbolic'],
];
const BARS = 5;
const ANSWER_WIDTH = 400, ANSWER_HEIGHT = 300, WORDS_WIDTH = 440;
const FOLDER = import.meta.url.replace(/^file:\/\//, '').replace(/\/[^/]*$/, '');
const ICON = 'dev.versailles.Versailles';

const output = new GioUnix.OutputStream({fd: 1, close_fd: false});
function write(line) {
    try {
        output.write_all(new TextEncoder().encode(`${JSON.stringify(line)}\n`), null);
    } catch {
        // Nobody hears any more: the program ended without a word.
        exit(0);
    }
}
const tell = (event, details = {}) => write({event, details});

let portuguese = false;
const say = (pt, en) => portuguese ? pt : en;

/** One timer of each kind: a new one takes the place of the last. */
const timers = new Map();
function cancel(name) {
    if (timers.has(name)) GLib.source_remove(timers.get(name));
    timers.delete(name);
}
function after(name, ms, work) {
    cancel(name);
    timers.set(name, GLib.timeout_add(GLib.PRIORITY_DEFAULT, ms, () => {
        if (work() === GLib.SOURCE_CONTINUE) return GLib.SOURCE_CONTINUE;
        timers.delete(name);
        return GLib.SOURCE_REMOVE;
    }));
}

/** A window in the layer over all the others, which takes neither the keyboard nor any room. `resizable`: as large as its edges
 *  make it, and not as what is in it. */
function layer(name, edges, resizable = false) {
    const window = new Gtk.Window({decorated: false, resizable});
    Layer.init_for_window(window);
    Layer.set_namespace(window, name);
    Layer.set_layer(window, Layer.Layer.OVERLAY);
    Layer.set_keyboard_mode(window, Layer.KeyboardMode.NONE);
    for (const edge of edges) Layer.set_anchor(window, edge, true);
    window.add_css_class('versailles');
    return window;
}

/** Once what was just changed in a window is on the screen, or right away when the window is not. */
function onceDrawn(window, work) {
    const clock = window.get_mapped() ? window.get_frame_clock() : null;
    if (!clock) {
        work();
        return;
    }
    const drawn = clock.connect('after-paint', () => {
        clock.disconnect(drawn);
        GLib.idle_add(GLib.PRIORITY_HIGH, () => {
            // Hyprland has it by the time it answers.
            Gdk.Display.get_default().sync();
            work();
            return GLib.SOURCE_REMOVE;
        });
    });
    window.queue_draw();
}

/** A button the person clicks. The mouse of the program does not reach it, and while it acts no click counts either way. */
function button(style, label, icon, name, work) {
    const made = new Gtk.Button({css_classes: ['versailles-button', style], valign: Gtk.Align.CENTER, can_focus: false, focus_on_click: false});
    if (icon) made.child = new Gtk.Image({icon_name: icon, pixel_size: 16});
    else made.label = label;
    if (name) made.update_property([Gtk.AccessibleProperty.LABEL], [name]);
    made.connect('clicked', () => { if (!ui?.through) work(); });
    return made;
}

function words(style, width) {
    return new Gtk.Label({css_classes: [style], wrap: true, wrap_mode: Pango.WrapMode.WORD_CHAR, xalign: 0, max_width_chars: width, natural_wrap_mode: Gtk.NaturalWrapMode.WORD});
}

function meter() {
    const made = new Gtk.Box({css_classes: ['versailles-meter'], spacing: 3, valign: Gtk.Align.CENTER});
    for (let i = 0; i < BARS; i++) made.append(new Gtk.Box({css_classes: ['versailles-level'], valign: Gtk.Align.CENTER, width_request: 3, height_request: 4}));
    return made;
}

class Interface {
    constructor() {
        this.state = IDLE;
        this.cards = layer('versailles', [Layer.Edge.TOP]);
        Layer.set_margin(this.cards, Layer.Edge.TOP, 12);
        this.column = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL, spacing: 8, halign: Gtk.Align.CENTER});
        this.cards.child = this.column;
        this.buildBar();
        this.buildPill();
        this.buildAnswer();
        this.buildMarks();
        this.cards.connect('map', () => {
            // Told by its frames where each thing ended up, for the clicks on them and for the room around them.
            this.cards.get_surface().connect('layout', () => GLib.idle_add(GLib.PRIORITY_HIGH, () => {
                this.measure();
                return GLib.SOURCE_REMOVE;
            }));
        });
        this.style = new Gtk.CssProvider();
        Gtk.StyleContext.add_provider_for_display(Gdk.Display.get_default(), this.style, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
        this.system = new Gio.Settings({schema_id: 'org.gnome.desktop.interface'});
        this.system.connect('changed::color-scheme', () => this.paint());
        // Omarchy puts another folder in the place of the theme, so it is the one around it that is watched.
        const current = Gio.File.new_for_path(`${GLib.get_home_dir()}/.local/state/omarchy/current`);
        this.colors = current.get_child('theme').get_child('colors.toml');
        if (current.query_exists(null)) {
            this.monitor = current.monitor_directory(Gio.FileMonitorFlags.WATCH_MOVES, null);
            this.monitor.connect('changed', () => after('colors', 200, () => this.paint()));
        }
        this.setTheme({theme: 'system'});
    }

    // MARK: Look

    setTheme({theme}) {
        this.theme = theme;
        this.paint();
    }

    /** The colors of the theme of Omarchy; without it, or when the person chose light or dark, the ones Versailles has everywhere. */
    paint() {
        let dark = this.theme === 'dark' || (this.theme === 'system' && this.system.get_string('color-scheme') === 'prefer-dark');
        let [back, front, accent] = dark ? ['#1c1c20', '#ffffff', '#3a8bff'] : ['#fcfcfd', '#1c1c20', '#3a8bff'], main = '#0865df', onMain = '#ffffff';
        if (this.theme === 'system') {
            try {
                const text = new TextDecoder().decode(this.colors.load_contents(null)[1]);
                const color = name => text.match(new RegExp(`^${name}\\s*=\\s*"(#[0-9a-fA-F]{6})"`, 'm'))?.[1];
                const found = [color('background'), color('foreground'), color('accent')];
                if (found.every(Boolean)) {
                    [back, front, accent] = found;
                    main = accent;
                    const [red, green, blue] = [1, 3, 5].map(at => parseInt(accent.slice(at, at + 2), 16));
                    onMain = red * 0.299 + green * 0.587 + blue * 0.114 > 140 ? '#101014' : '#ffffff';
                }
            } catch {} // Not Omarchy, or in the middle of a change: it is painted again after it.
        }
        this.style.load_from_string(`
            window.versailles { background: transparent; }
            .versailles-pill, .versailles-answer, .versailles-bar {
                background-color: alpha(${back}, 0.97); color: ${front}; border: 1px solid alpha(${front}, 0.14); margin: 0 18px;
                box-shadow: 0 4px 14px rgba(0, 0, 0, 0.35);
            }
            .versailles-pill { border-radius: 26px; padding: 8px 10px 8px 16px; min-height: 36px; }
            .versailles-answer { border-radius: 20px; padding: 14px 12px 14px 18px; }
            .versailles-bar { border-radius: 22px; padding: 12px 14px 14px 16px; min-width: 390px; }
            .versailles-column > :last-child, .versailles-last { margin-bottom: 22px; }
            .versailles-title { font-weight: 600; font-size: 15px; }
            .versailles-detail, .versailles-status { font-size: 13px; color: alpha(${front}, 0.72); }
            .versailles-text { font-size: 14px; }
            .versailles-meter { min-height: 24px; }
            .versailles-level { border-radius: 2px; background-color: ${accent}; }
            .versailles-lively .versailles-mark { color: ${accent}; }
            .versailles-failed .versailles-mark { color: #e5484d; }
            .versailles-button { font-weight: 600; font-size: 14px; border-radius: 18px; padding: 8px 16px; border: none; box-shadow: none; background-image: none; min-height: 0; min-width: 0; }
            .versailles-round { padding: 9px; }
            .versailles-round, .versailles-plain { background-color: alpha(${front}, 0.12); color: ${front}; }
            .versailles-round:hover, .versailles-plain:hover { background-color: alpha(${front}, 0.24); }
            .versailles-main { background-color: ${main}; color: ${onMain}; }
            .versailles-main:hover { background-color: alpha(${main}, 0.85); }
            .versailles-entry { border-radius: 14px; padding: 6px 14px; font-size: 14px; background: alpha(${front}, 0.08); color: ${front}; caret-color: ${front}; outline: none; border: none; box-shadow: none; }
            .versailles-frame { border: 3px solid ${accent}; border-radius: 8px; background: transparent; }
            .versailles-behind { background-color: rgba(0, 0, 0, 0.01); }`);
    }

    // MARK: Where things are

    get shown() { return [this.bar, this.pill, this.answer].filter(card => card.visible); }

    /** Only what is drawn takes the mouse, and for a moment nothing does while the program uses it. */
    measure() {
        if (!this.cards.get_mapped()) return;
        const places = this.shown.filter(card => card.get_width() > 0).map(card => card.compute_bounds(this.cards)).filter(([known]) => known)
            .map(([, {origin, size}]) => [origin.x, origin.y, size.width, size.height].map(Math.round));
        // Not laid out yet: until it is, all of it takes the mouse, for Hyprland looks at what is under one that rests only now.
        if (!places.length && !this.through) return;
        const told = JSON.stringify([places, this.through]);
        if (told === this.told) return;
        this.told = told;
        const region = new Cairo.Region();
        if (!this.through) for (const [x, y, width, height] of places) region.unionRectangle({x, y, width, height});
        this.cards.get_surface().set_input_region(region);
        this.cards.queue_draw();
        write({places});
    }

    place() {
        this.told = null;
        const shown = this.shown;
        if (!shown.length) {
            if (this.cards.visible) {
                this.cards.visible = false;
                write({places: []});
            }
            return;
        }
        for (const card of [this.bar, this.pill, this.answer]) card[card === shown.at(-1) ? 'add_css_class' : 'remove_css_class']('versailles-last');
        this.cards.set_default_size(-1, -1);
        this.cards.visible = true;
        this.measure();
    }

    appear(card) {
        card.visible = true;
        this.place();
    }

    leave(card) {
        if (!card.visible) return;
        card.visible = false;
        this.place();
    }

    /** The mouse of the program reaches what is under the pill, never the pill. Said once Hyprland knows. It lasts until the
     *  program says that it let go of the mouse, and a moment more for what is still on its way here. */
    letInputThrough(done) {
        this.through = true;
        this.solidIn(5000);
        this.measure();
        onceDrawn(this.cards, done);
    }

    solidIn(ms) {
        after('input', ms, () => {
            this.through = false;
            this.measure();
        });
    }

    /** The picture for the model shows only the person's screen. */
    vanish(done) {
        const windows = [this.cards, this.frame, this.pointer].filter(window => window.get_mapped());
        let left = windows.length;
        if (!left) done();
        for (const window of windows) {
            // Of what is in it, for GTK does not look at the opacity of a window itself. And not quite 0: with nothing at all to
            // draw it draws no frame, and what was there would stay. This is the least it keeps, one step of a color.
            window.child.opacity = 1 / 255;
            onceDrawn(window, () => { if (!--left) done(); });
        }
        // Whatever becomes of the picture, they are not lost.
        after('vanish', 3000, () => this.reappear());
    }

    reappear() {
        cancel('vanish');
        for (const window of [this.cards, this.frame, this.pointer]) window.child.opacity = 1;
    }

    // MARK: Pill

    buildPill() {
        this.pill = new Gtk.Box({css_classes: ['versailles-pill'], spacing: 12, visible: false, halign: Gtk.Align.CENTER});
        this.mark = new Gtk.Image({css_classes: ['versailles-mark'], pixel_size: 22});
        this.meter = meter();
        const text = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL, valign: Gtk.Align.CENTER, hexpand: true});
        // What the person approves is never cut.
        this.title = words('versailles-title', 52);
        this.detail = words('versailles-detail', 60);
        text.append(this.title);
        text.append(this.detail);
        this.stop = button('versailles-round', null, 'media-playback-stop-symbolic', say('Parar', 'Stop'), () => {
            if (this.holding) {
                this.holding = false;
                this.hide();
            } else {
                tell('stop');
            }
        });
        this.deny = button('versailles-plain', '', null, null, () => this.answerQuestion('denied'));
        this.approve = button('versailles-main', '', null, null, () => this.answerQuestion('approved'));
        for (const part of [this.mark, this.meter, text, this.stop, this.deny, this.approve]) this.pill.append(part);
        this.column.append(this.pill);
    }

    setLevel({level}) {
        const shown = this.bar.visible ? this.barMeter : this.meter;
        if (!shown.visible) return;
        const loud = Math.min(1, Math.max(0, level) * 6);
        for (let bar = shown.get_first_child(), i = 0; bar; bar = bar.get_next_sibling(), i++)
            bar.height_request = 4 + Math.round(18 * loud * (1 - Math.abs(i - (BARS - 1) / 2) / BARS));
    }

    show({state, title, detail}) {
        // Only `ask` puts a question on the screen.
        if (state === ASKING || (state === IDLE && this.holding)) return;
        if (this.bar.visible && this.barHears) {
            if (state <= LISTENING || state >= INTERRUPTED) {
                this.state = state;
                this.setBarListening(state === LISTENING, state === FAILED ? detail : null);
                return;
            }
            this.closeBar();
        }
        if (state === IDLE && !this.pill.visible) {
            this.state = IDLE;
            return;
        }
        if (state !== ACTING) this.clearMarks();
        // An answer still being read stays while the microphone waits for the next request.
        if (state !== IDLE && !(state === LISTENING && this.answerComplete)) this.leave(this.answer);
        // The words of a failure or a notice stay for as long as they take to read.
        this.holding = !!detail && (state === INTERRUPTED || state === FAILED);
        this.state = state;
        this.draw(title || say(...STATES[state]), detail);
        if (this.holding) after('pill', state === FAILED ? 6000 : 3000, () => { this.holding = false; this.hide(); });
        else if (state === IDLE) after('pill', 1500, () => this.hide());
        else cancel('pill');
    }

    draw(title, detail) {
        const asking = this.state === ASKING;
        // A failure says it all by itself.
        if (this.state === FAILED && detail) [title, detail] = [detail, ''];
        this.title.label = title;
        this.detail.label = detail ?? '';
        this.detail.visible = !!detail;
        // Its own mark while all goes well.
        this.mark.icon_name = STATES[this.state][2] ?? `${ICON}-symbolic`;
        this.mark.visible = this.state !== LISTENING;
        this.meter.visible = this.state === LISTENING;
        this.stop.visible = !asking && this.state !== IDLE;
        this.stop.child.icon_name = this.holding ? 'window-close-symbolic' : 'media-playback-stop-symbolic';
        this.approve.label = say('Confirmar', 'Confirm');
        this.deny.visible = this.approve.visible = asking;
        for (const [name, on] of [['versailles-failed', this.state === FAILED], ['versailles-lively', asking || !STATES[this.state][2]]])
            this.pill[on ? 'add_css_class' : 'remove_css_class'](name);
        this.appear(this.pill);
    }

    hide() {
        this.clearMarks();
        this.endQuestion();
        if (!this.holding) this.leave(this.pill);
        // A whole answer stays for as long as it takes to read.
        if (!this.answerComplete) this.leave(this.answer);
    }

    // MARK: Questions

    ask({id, summary, seconds}) {
        this.holding = false;
        cancel('pill');
        this.leave(this.answer);
        this.answerComplete = false;
        this.question = id;
        this.hint = this.invitation = '';
        const deadline = GLib.get_monotonic_time() / 1e6 + seconds;
        this.state = ASKING;
        const count = () => {
            const left = Math.max(0, Math.ceil(deadline - GLib.get_monotonic_time() / 1e6));
            this.deny.label = `${say('Cancelar', 'Cancel')} ${left}`;
            return left > 0 ? GLib.SOURCE_CONTINUE : GLib.SOURCE_REMOVE;
        };
        count();
        this.draw(summary, '');
        after('question', 1000, count);
    }

    /** Under the question: how to answer by voice, or what was wrong with the answer, which comes first. */
    drawHint(change) {
        Object.assign(this, change);
        if (this.state !== ASKING || !this.pill.visible) return;
        this.detail.label = this.hint || this.invitation;
        this.detail.visible = !!this.detail.label;
        this.place();
    }

    answerQuestion(answer) {
        const id = this.question;
        this.endQuestion();
        if (id) tell(answer, {id});
    }

    endQuestion() {
        this.question = null;
        cancel('question');
    }

    // MARK: Answer

    buildAnswer() {
        this.answer = new Gtk.Box({css_classes: ['versailles-answer'], spacing: 12, visible: false, halign: Gtk.Align.CENTER});
        this.text = words('versailles-text', 56);
        this.text.valign = Gtk.Align.START;
        this.scroll = new Gtk.ScrolledWindow({
            child: this.text, hscrollbar_policy: Gtk.PolicyType.NEVER, width_request: ANSWER_WIDTH, hexpand: true,
            propagate_natural_height: true, max_content_height: ANSWER_HEIGHT,
        });
        this.answer.append(this.scroll);
        const close = button('versailles-round', null, 'window-close-symbolic', say('Fechar', 'Close'), () => this.closeAnswer());
        close.valign = Gtk.Align.START;
        this.answer.append(close);
        this.column.append(this.answer);
    }

    /** `brief`: a word back to a "thank you", gone in a moment. */
    showAnswer({text, complete, brief}) {
        // A question on the screen is never covered.
        if (!text || (this.state === ASKING && this.pill.visible)) return;
        this.text.label = text;
        this.answerComplete = complete;
        this.appear(this.answer);
        if (complete) {
            after('answer', brief ? 1500 : Math.min(Math.max(text.length * 60, 6000), 60000), () => this.closeAnswer());
            // All that goes on beside a whole answer is its reading aloud.
            if (this.pill.visible && [THINKING, ACTING].includes(this.state)) {
                this.state = SPEAKING;
                this.draw(say(...STATES[SPEAKING]), '');
            }
        } else {
            cancel('answer');
            // What is being written is at the end.
            const place = this.scroll.vadjustment;
            after('scroll', 50, () => { place.value = place.upper - place.page_size; });
        }
    }

    closeAnswer() {
        cancel('answer');
        this.answerComplete = false;
        this.leave(this.answer);
    }

    // MARK: Where it acts

    buildMarks() {
        const edges = [Layer.Edge.TOP, Layer.Edge.LEFT];
        this.frame = layer('versailles-marks', edges);
        this.frame.child = new Gtk.Box({css_classes: ['versailles-frame']});
        this.pointer = layer('versailles-marks', edges);
        this.picture = new Gtk.Image({pixel_size: 48});
        this.pointer.child = this.picture;
        for (const window of [this.frame, this.pointer]) {
            // From the corner of the screen, not of what the bar leaves free.
            Layer.set_exclusive_zone(window, -1);
            window.connect('map', () => window.get_surface().set_input_region(new Cairo.Region()));
        }
    }

    /** A mark is as large as what it shows, on the screen where that is. */
    markAt(window, x, y, width, height) {
        const screens = [...Gdk.Display.get_default().get_monitors()];
        const [middleX, middleY] = [x + width / 2, y + height / 2];
        const screen = screens.find(({geometry: g}) => middleX >= g.x && middleX < g.x + g.width && middleY >= g.y && middleY < g.y + g.height);
        if (!screen) {
            window.visible = false;
            return;
        }
        if (Layer.get_monitor(window) !== screen) Layer.set_monitor(window, screen);
        Layer.set_margin(window, Layer.Edge.LEFT, Math.round(x - screen.geometry.x));
        Layer.set_margin(window, Layer.Edge.TOP, Math.round(y - screen.geometry.y));
        window.set_size_request(Math.round(width), Math.round(height));
        window.set_default_size(Math.round(width), Math.round(height));
        window.visible = true;
    }

    highlight({x, y, width, height}) {
        if (width > 0 && height > 0) this.markAt(this.frame, x - 3, y - 3, width + 6, height + 6);
        else this.frame.visible = false;
    }

    /** `mode`: as in `LinuxUIHost.pointerUpdate`. */
    point({x, y, mode}) {
        const picture = [null, 'moving', 'click', 'typing'][mode];
        if (!picture) {
            this.pointer.visible = false;
            return;
        }
        if (picture !== this.pictureShown) this.picture.set_from_file(`${FOLDER}/${this.pictureShown = picture}.svg`);
        // The tip of the arrow, in the picture.
        this.markAt(this.pointer, x - 16, y - 14, 48, 48);
    }

    clearMarks() { this.frame.visible = this.pointer.visible = false; }

    // MARK: Bar

    buildBar() {
        this.bar = new Gtk.Box({css_classes: ['versailles-bar'], orientation: Gtk.Orientation.VERTICAL, spacing: 10, visible: false, halign: Gtk.Align.CENTER});
        const top = new Gtk.Box({spacing: 10});
        this.barMeter = meter();
        this.status = new Gtk.Label({css_classes: ['versailles-status'], hexpand: true, xalign: 0, ellipsize: Pango.EllipsizeMode.END});
        const voice = button('versailles-plain', say('Falar', 'Speak'), null, null, () => tell('voice'));
        const close = button('versailles-round', null, 'window-close-symbolic', say('Fechar', 'Close'), () => this.cancelBar());
        for (const part of [this.barMeter, this.status, voice, close]) top.append(part);
        this.entry = new Gtk.Entry({css_classes: ['versailles-entry'], placeholder_text: say('Digite aqui…', 'Type here…'), hexpand: true});
        this.entry.connect('activate', () => {
            const text = this.entry.text.trim();
            this.stopListening();
            // First, so that the request finds the person's program in front.
            this.closeBar();
            if (text) tell('text', {text});
        });
        this.entry.connect('changed', () => { if (this.bar.visible && this.entry.text) this.stopListening(); });
        this.bar.append(top);
        this.bar.append(this.entry);
        this.column.append(this.bar);
        const keys = new Gtk.EventControllerKey({propagation_phase: Gtk.PropagationPhase.CAPTURE});
        keys.connect('key-pressed', (_c, key) => {
            if (key !== Gdk.KEY_Escape || !this.bar.visible) return false;
            this.cancelBar();
            return true;
        });
        this.cards.add_controller(keys);
        this.behind = [];
    }

    openBar({voice}) {
        if (this.bar.visible) return;
        this.barHears = voice;
        this.entry.text = '';
        this.setBarListening(false);
        this.pill.visible = false;
        // A click anywhere else closes it, and does nothing more. Put there before the bar, it is under it.
        this.cards.visible = false;
        for (const screen of Gdk.Display.get_default().get_monitors()) {
            const window = layer('versailles-behind', [Layer.Edge.TOP, Layer.Edge.BOTTOM, Layer.Edge.LEFT, Layer.Edge.RIGHT], true);
            window.child = new Gtk.Box({css_classes: ['versailles-behind'], hexpand: true, vexpand: true});
            Layer.set_monitor(window, screen);
            Layer.set_exclusive_zone(window, -1);
            const press = new Gtk.GestureClick({button: 0});
            press.connect('pressed', () => this.cancelBar());
            window.add_controller(press);
            window.present();
            this.behind.push(window);
        }
        Layer.set_keyboard_mode(this.cards, Layer.KeyboardMode.EXCLUSIVE);
        this.appear(this.bar);
        this.entry.grab_focus();
        tell('opened');
    }

    /** Words were heard: the bar leaves, unless the person is typing. */
    giveWay() {
        if (this.bar.visible && this.entry.text) return false;
        if (this.bar.visible) {
            const heard = this.barHears;
            this.closeBar();
            if (heard) this.show({state: LISTENING});
        }
        return true;
    }

    closeBar() {
        if (!this.bar.visible) return;
        Layer.set_keyboard_mode(this.cards, Layer.KeyboardMode.NONE);
        for (const window of this.behind) window.destroy();
        this.behind = [];
        this.leave(this.bar);
        // Before anything else is told: the window that was in front has the keyboard back by then.
        Gdk.Display.get_default().sync();
    }

    cancelBar() {
        this.stopListening();
        this.closeBar();
        tell('cancelled');
    }

    stopListening() {
        if (!this.listening) return;
        this.setBarListening(false);
        tell('quiet');
    }

    setBarListening(on, problem) {
        this.listening = on;
        this.barMeter.visible = on;
        this.status.label = problem || (on ? say('Ouvindo. Fale ou digite.', 'Listening. Speak or type.') : say('Pronto. Fale ou digite.', 'Ready. Speak or type.'));
        // Typed before the microphone opened.
        if (on && this.entry.text) this.stopListening();
    }

    /** As on the Mac, the shortcut also closes what it opened. */
    talk() {
        if (this.bar.visible) this.cancelBar();
        else tell('shortcut');
    }
}

// MARK: - The icon of the tray

const ITEM = `<node><interface name="org.kde.StatusNotifierItem">
  <property name="Category" type="s" access="read"/><property name="Id" type="s" access="read"/><property name="Title" type="s" access="read"/>
  <property name="Status" type="s" access="read"/><property name="IconName" type="s" access="read"/><property name="ItemIsMenu" type="b" access="read"/>
  <property name="Menu" type="o" access="read"/>
  <method name="Activate"><arg type="i" direction="in"/><arg type="i" direction="in"/></method>
  <method name="SecondaryActivate"><arg type="i" direction="in"/><arg type="i" direction="in"/></method>
  <method name="ContextMenu"><arg type="i" direction="in"/><arg type="i" direction="in"/></method>
  <method name="Scroll"><arg type="i" direction="in"/><arg type="s" direction="in"/></method>
</interface></node>`;
const MENU = `<node><interface name="com.canonical.dbusmenu">
  <property name="Version" type="u" access="read"/><property name="TextDirection" type="s" access="read"/><property name="Status" type="s" access="read"/>
  <property name="IconThemePath" type="as" access="read"/>
  <method name="GetLayout"><arg type="i" direction="in"/><arg type="i" direction="in"/><arg type="as" direction="in"/>
    <arg type="u" direction="out"/><arg type="(ia{sv}av)" direction="out"/></method>
  <method name="GetGroupProperties"><arg type="ai" direction="in"/><arg type="as" direction="in"/><arg type="a(ia{sv})" direction="out"/></method>
  <method name="GetProperty"><arg type="i" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="out"/></method>
  <method name="Event"><arg type="i" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="in"/><arg type="u" direction="in"/></method>
  <method name="EventGroup"><arg type="a(isvu)" direction="in"/><arg type="ai" direction="out"/></method>
  <method name="AboutToShow"><arg type="i" direction="in"/><arg type="b" direction="out"/></method>
  <method name="AboutToShowGroup"><arg type="ai" direction="in"/><arg type="ai" direction="out"/><arg type="ai" direction="out"/></method>
  <signal name="LayoutUpdated"><arg type="u"/><arg type="i"/></signal>
</interface></node>`;

/** The one every tray understands, the one of Omarchy included. The bus lets go of it with this program. */
class Icon {
    constructor(talk) {
        this.talk = talk;
        this.shortcut = '';
        this.Version = 3;
        this.TextDirection = 'ltr';
        this.Status = 'normal';
        this.IconThemePath = [];
        this.revision = 1;
        this.object = Gio.DBusExportedObject.wrapJSObject(MENU, this);
        this.object.export(Gio.DBus.session, '/Menu');
        this.item = Gio.DBusExportedObject.wrapJSObject(ITEM, {
            Category: 'ApplicationStatus', Id: 'versailles', Title: 'Versailles', Status: 'Active', IconName: `${ICON}-symbolic`, ItemIsMenu: false, Menu: '/Menu',
            Activate: () => talk(), SecondaryActivate: () => tell('settings'), ContextMenu: () => {}, Scroll: () => {},
        });
        this.item.export(Gio.DBus.session, '/StatusNotifierItem');
        // The tray may start after this, or start again.
        Gio.bus_watch_name(Gio.BusType.SESSION, 'org.kde.StatusNotifierWatcher', Gio.BusNameWatcherFlags.NONE, () => {
            Gio.DBus.session.call('org.kde.StatusNotifierWatcher', '/StatusNotifierWatcher', 'org.kde.StatusNotifierWatcher', 'RegisterStatusNotifierItem',
                new GLib.Variant('(s)', [Gio.DBus.session.get_unique_name()]), null, Gio.DBusCallFlags.NONE, 2000, null, null);
        }, null);
    }

    get entries() {
        return [
            null, [say('Falar agora', 'Speak now') + (this.shortcut ? `  (${this.shortcut})` : ''), () => this.talk()], null,
            [say('Configurações…', 'Settings…'), () => tell('settings')], [say('Assistente inicial…', 'Welcome guide…'), () => tell('welcome')], null,
            [say('Parar agente', 'Stop agent'), () => tell('stop')], [say('Sair do Versailles', 'Quit Versailles'), () => tell('quit')],
        ];
    }

    properties(id) {
        if (id === 0) return {'children-display': new GLib.Variant('s', 'submenu')};
        const entry = this.entries[id];
        // An underline before a letter would be taken for its key.
        return entry ? {label: new GLib.Variant('s', entry[0].replaceAll('_', '__'))} : {type: new GLib.Variant('s', 'separator')};
    }

    setShortcut(name) {
        this.shortcut = name;
        this.object.emit_signal('LayoutUpdated', new GLib.Variant('(ui)', [++this.revision, 0]));
    }

    GetLayout(parent) {
        const children = parent === 0 ? this.entries.map((_e, id) => id).slice(1).map(id => new GLib.Variant('(ia{sv}av)', [id, this.properties(id), []])) : [];
        return [this.revision, [parent, this.properties(parent), children]];
    }
    GetGroupProperties(ids) { return (ids.length ? ids : this.entries.map((_e, id) => id)).map(id => [id, this.properties(id)]); }
    GetProperty(id, name) { return this.properties(id)[name] ?? new GLib.Variant('s', ''); }
    Event(id, kind) { if (kind === 'clicked') this.entries[id]?.[1](); }
    EventGroup(events) {
        for (const [id, kind] of events) this.Event(id, kind);
        return [];
    }
    AboutToShow() { return false; }
    AboutToShowGroup() { return [[], []]; }
}

// MARK: - What it is told

let ui = null, icon = null;
const METHODS = {
    Attach(options) {
        portuguese = options.portuguese;
        ui = new Interface();
        if (options.icon) icon = new Icon(() => ui.talk());
    },
    Pill: arguments_ => ui.show(arguments_),
    Level: arguments_ => ui.setLevel(arguments_),
    Ask: arguments_ => ui.ask(arguments_),
    Hint: ({text}) => ui.drawHint({hint: text ?? ''}),
    Invite: ({text}) => ui.drawHint({invitation: text ?? ''}),
    Answer: arguments_ => ui.showAnswer(arguments_),
    Hide: () => ui.hide(),
    Highlight: arguments_ => ui.highlight(arguments_),
    Point: arguments_ => ui.point(arguments_),
    Bar: arguments_ => ui.openBar(arguments_),
    GiveWay: (_none, answer) => answer(ui.giveWay()),
    CloseBar: () => ui.closeBar(),
    BarStatus: ({text}) => { ui.status.label = text; },
    Theme: arguments_ => ui.setTheme(arguments_),
    Shortcut: ({name}) => icon?.setShortcut(name),
    Talk: () => ui.talk(),
    Through: (_none, answer) => ui.letInputThrough(() => answer(true)),
    Solid: () => ui.solidIn(400),
    Vanish: (_none, answer) => ui.vanish(() => answer(true)),
    Appear: () => ui.reappear(),
};

// Without these no window goes over the others, and in their place there would be ordinary ones, in the way.
if (!Gtk.init_check() || !Layer.is_supported()) exit(1);

const loop = new GLib.MainLoop(null, false);
const input = new Gio.DataInputStream({base_stream: new GioUnix.InputStream({fd: 0, close_fd: false})});
const next = () => input.read_line_async(GLib.PRIORITY_DEFAULT, null, (_s, result) => {
    const [line] = input.read_line_finish_utf8(result);
    // The program ended, and what it shows with it.
    if (line === null) {
        loop.quit();
        return;
    }
    const {method, id, arguments: arguments_} = JSON.parse(line);
    try {
        if (ui || method === 'Attach') METHODS[method]?.(arguments_, value => write({reply: id, value}));
    } catch (e) {
        // Without what it was told, which may be what the person said. Whoever waits is told no by the silence.
        printerr(`overlay: ${method}: ${e.name}`);
    }
    next();
});
next();
loop.run();
