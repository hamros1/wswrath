module viewcontrols;

import nativegui;
import std.string : toStringz;

void on(Widget widget, string signal, Callback fn, int tag = 0)
{
    g_signal_connect_data(widget, signal.toStringz, fn, cast(void*)cast(size_t)tag, null, 0);
}

int tag(void* data) { return cast(int)cast(size_t)data; }
Widget box(int axis, int gap) { return gtk_box_new(axis,gap); }
void add(Widget parent, Widget child, bool expand = false)
{
    gtk_box_pack_start(parent,child,expand,expand,0);
}

Widget label(string text, string name = "")
{
    auto w = gtk_label_new(text.toStringz);
    gtk_label_set_xalign(w,0);
    gtk_widget_set_name(w,name.toStringz);
    return w;
}

Widget button(string text, Callback fn, int id = 0)
{
    auto w = gtk_button_new_with_label(text.toStringz);
    on(w,"clicked",fn,id);
    return w;
}


void applyViewerStyle()
{
    auto provider = gtk_css_provider_new();
    enum css = q"CSS
window { background: #edf1f3; color: #172738; }
label { color: #273c49; }
#heading { font-size: 24px; font-weight: bold; color: #172738; }
#paneTitle { font-size: 16px; font-weight: bold; }
#file { color: #4a6270; }
#status { font-weight: bold; }
#current, #current label { background: #12645c; color: white; border-color: #12645c; text-shadow: none; }
button { padding: 5px 12px; }
CSS";
    gtk_css_provider_load_from_data(provider,css.ptr,css.length,null);
    gtk_style_context_add_provider_for_screen(gdk_screen_get_default(),provider,600);
    g_object_unref(provider);
}
