#!/usr/bin/python3
"""IBus input method that types what dictate.el sends it, in any program.

Make "Dictate" your input source and it passes every key through as
your keyboard layout would; you type as before.  dictate.el sends it
text over D-Bus (io.github.n0w1ht.Dictate) and it types it in the
window that has the focus:

  Context() -> (serial, before)
      serial counts the keys you pressed and the windows you went to,
      so dictate knows when what it typed can no longer be taken back;
      before is the text before the cursor, when the program tells it.
  Type(backspaces, text) -> typed
      press Backspace that many times, then type text; a new line is
      typed as Enter.  False when no window has the focus.
  TypePassword(text) -> typed
      type text only if the field with the focus says it is for a
      password or PIN; otherwise type nothing and return False.  For
      password-store-login.el, so that a password can't land in a chat.

Nothing is logged or kept.  ibus-daemon starts it with --ibus; run it
without to try it out: it registers itself, and `ibus engine dictate`
turns it on.
"""

import sys

import gi

gi.require_version("IBus", "1.0")
from gi.repository import GLib, GObject, Gio, IBus  # noqa: E402

SERVICE = "io.github.n0w1ht.Dictate"
PATH = "/io/github/n0w1ht/Dictate"
COMPONENT = "io.github.n0w1ht.Dictate.Engine"

INTERFACE = f"""
<node>
  <interface name="{SERVICE}">
    <method name="Context">
      <arg type="u" name="serial" direction="out"/>
      <arg type="s" name="before" direction="out"/>
    </method>
    <method name="Type">
      <arg type="u" name="backspaces" direction="in"/>
      <arg type="s" name="text" direction="in"/>
      <arg type="b" name="typed" direction="out"/>
    </method>
    <method name="TypePassword">
      <arg type="s" name="text" direction="in"/>
      <arg type="b" name="typed" direction="out"/>
    </method>
  </interface>
</node>
"""

# evdev key codes, which IBus wants with the key symbols
KEYCODE_BACKSPACE = 14
KEYCODE_ENTER = 28

MODIFIER_KEYS = {
    IBus.KEY_Shift_L, IBus.KEY_Shift_R, IBus.KEY_Control_L, IBus.KEY_Control_R,
    IBus.KEY_Alt_L, IBus.KEY_Alt_R, IBus.KEY_Super_L, IBus.KEY_Super_R,
    IBus.KEY_Meta_L, IBus.KEY_Meta_R, IBus.KEY_ISO_Level3_Shift,
    IBus.KEY_Caps_Lock, IBus.KEY_Num_Lock,
}

# Keys this engine sent itself; some programs pass them through it again.
OWN_KEYS = IBus.ModifierType.FORWARD_MASK | IBus.ModifierType.IGNORED_MASK


PASSWORD_PURPOSES = (IBus.InputPurpose.PASSWORD, IBus.InputPurpose.PIN)


class State:
    serial = 0       # keys pressed and focus changes so far
    focused = None   # the engine of the window with the focus
    purpose = IBus.InputPurpose.FREE_FORM   # what its field is for


def changed():
    State.serial = (State.serial + 1) % 2**32


class DictateEngine(IBus.Engine):
    __gtype_name__ = "DictateEngine"

    def do_process_key_event(self, keyval, keycode, state):
        if not (state & (IBus.ModifierType.RELEASE_MASK | OWN_KEYS)) \
           and keyval not in MODIFIER_KEYS:
            changed()
        return False                    # the program handles the key

    def do_focus_in(self):
        State.focused = self
        changed()

    def do_focus_out(self):
        if State.focused is self:
            State.focused = None
            State.purpose = IBus.InputPurpose.FREE_FORM
        changed()

    def do_set_content_type(self, purpose, _hints):
        State.purpose = purpose

    def do_enable(self):
        # Ask the program to tell us the text around the cursor.
        self.get_surrounding_text()

    def do_destroy(self):
        if State.focused is self:
            State.focused = None
        IBus.Engine.do_destroy(self)

    def press(self, keyval, keycode):
        self.forward_key_event(keyval, keycode, 0)
        self.forward_key_event(keyval, keycode, IBus.ModifierType.RELEASE_MASK)

    def type(self, backspaces, text):
        for _ in range(backspaces):
            self.press(IBus.KEY_BackSpace, KEYCODE_BACKSPACE)
        for i, line in enumerate(text.split("\n")):
            if i > 0:
                self.press(IBus.KEY_Return, KEYCODE_ENTER)
            if line:
                self.commit_text(IBus.Text.new_from_string(line))

    def before(self):
        text, cursor, _anchor = self.get_surrounding_text()
        return text.get_text()[:cursor] if text else ""


def on_call(_connection, _sender, _path, _interface, method, params, invocation):
    engine = State.focused
    if method == "Context":
        before = ""
        if engine:
            try:
                before = engine.before()
            except GLib.Error:
                pass
        invocation.return_value(GLib.Variant("(us)", (State.serial, before)))
    elif method == "Type":
        backspaces, text = params.unpack()
        if engine:
            engine.type(backspaces, text)
        invocation.return_value(GLib.Variant("(b)", (engine is not None,)))
    elif method == "TypePassword":
        (text,) = params.unpack()
        typed = engine is not None and State.purpose in PASSWORD_PURPOSES
        if typed:
            engine.type(0, text)
        invocation.return_value(GLib.Variant("(b)", (typed,)))


def on_bus(connection, _name):
    info = Gio.DBusNodeInfo.new_for_xml(INTERFACE).interfaces[0]
    connection.register_object(PATH, info, on_call, None, None)


def main():
    IBus.init()
    loop = GLib.MainLoop()
    bus = IBus.Bus()
    bus.connect("disconnected", lambda _bus: loop.quit())
    factory = IBus.Factory.new(bus.get_connection())
    factory.add_engine("dictate", GObject.type_from_name("DictateEngine"))
    if "--ibus" in sys.argv:
        bus.request_name(COMPONENT, 0)
    else:
        component = IBus.Component(
            name=COMPONENT, description="Dictate", version="1.0",
            license="GPL", author="n0w1ht", homepage="", textdomain="")
        component.add_engine(IBus.EngineDesc(
            name="dictate", longname="Dictate", description="Voice typing from Emacs",
            language="en", license="GPL", author="n0w1ht", icon="audio-input-microphone",
            layout="default"))
        bus.register_component(component)
    Gio.bus_own_name(Gio.BusType.SESSION, SERVICE, Gio.BusNameOwnerFlags.NONE,
                     on_bus, None, lambda *_: loop.quit())
    loop.run()


if __name__ == "__main__":
    main()
