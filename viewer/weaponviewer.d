module weaponviewer;

import itembrowser, portworkflow;
import nativegui, scene, viewport, viewcontrols, armorwindow, armorscene, characterlibrary;
import std.algorithm : clamp, endsWith, min;
import std.conv : to;
import std.exception : enforce;
import std.format : format;
import std.getopt : getopt, config;
import std.math : exp, PI;
import std.path : baseName;
import std.process : escapeShellCommand;
import std.stdio : writeln, stderr;
import std.string : fromStringz, toStringz, toLower, split;

enum usage = portHelp ~ "\nwswrath-viewer --items [PATCH_FOLDER] [--search=NAME_OR_ID]\nwswrath-viewer --armor [--port=OUTPUT_DIR] [--characters=ROOT] [--stage=STAGE --slot=Helmet --display=ID]\nwswrath-viewer --prepare-characters CLIENT_DATA [NEW_LIBRARY]\nwswrath-viewer [CUSTOM.m3|CUSTOM.m2 [DONOR.m2]] [--mesh=N] [--scale=S] [--texture=FILE.tex|FILE.blp] [--anchors=S0,S1,S2,D0,D1,D2]";
private App app;

class App
{
    Session session;
    Viewport[2] views;
    Widget panel;
    Widget window, status, copy, meshChoice, textureButton;
    bool settingSection, manualDonor;
    void delegate() onManualDonor;
    Widget[2] canvases, filenames;
    Widget[3] steps;
    Widget flipTip, flipFace;
    int[2] hover = [-1,-1];
    size_t section;
    float scale = 1;
    int dragSide = -1;
    uint dragButton;
    double lastX, lastY;
    bool showWire;

    this(size_t section, float scale, Widget parent = null, Widget parentWindow = null)
    {
        this.section = section;
        this.scale = scale;
        session = new Session;
        foreach (ref v; views) v = new Viewport;
        window = parentWindow;
        if (!parent)
        {
            window = gtk_window_new(0);
            gtk_window_set_title(window,"Weapon fitting · WildStar to Wrath");
            gtk_window_set_default_size(window,1100,650);
            on(window,"destroy",cast(Callback)&quit);
        }
        auto root = panel = box(1,10);
        g_object_set_data(root, "wswrath-fitter", cast(void*)this);
        gtk_container_set_border_width(root,16);
        if (parent) add(parent,root,true); else gtk_container_add(window,root);
        auto header = box(0,8);
        add(root,header);
        add(header,label("Weapon fitting","heading"),true);
        if (!parent) add(header,button("WildStar items…",cast(Callback)&browseWildStar));
        if (!parent) add(header,button("Armor preview…",cast(Callback)&openArmor));
        add(header,button("Reset view",cast(Callback)&resetCamera));
        copy = button("Copy CLI fit",cast(Callback)&copyFit);
        add(header,copy);
        auto panes = box(0,10);
        gtk_box_set_homogeneous(panes,1);
        add(root,panes,true);
        auto metaHeight = gtk_size_group_new(2); // GTK_SIZE_GROUP_VERTICAL
        scope(exit) g_object_unref(metaHeight);
        foreach (side; 0 .. 2)
        {
            auto pane = box(1,5);
            add(panes,pane,true);
            auto bar = box(0,8);
            add(pane,bar);
            add(bar,label(side ? "Donor weapon" : "Custom weapon","paneTitle"),true);
            add(bar,button(side ? "Open M2…" : "Open model…",cast(Callback)&openModel,side));
            filenames[side] = label(side ? "Select the Wrath donor" : "Select a WildStar M3 or staged M2","file");
            gtk_label_set_ellipsize(filenames[side],2);
            if (side)
            {
                add(pane,filenames[side]);
                gtk_size_group_add_widget(metaHeight,filenames[side]);
            }
            else
            {
                auto sourceBar = box(0,6);
                add(pane,sourceBar);
                gtk_size_group_add_widget(metaHeight,sourceBar);
                add(sourceBar,filenames[side],true);
                add(sourceBar,label("Mesh"));
                meshChoice = gtk_spin_button_new_with_range(0,0,1);
                on(meshChoice,"value-changed",cast(Callback)&changeSection);
                add(sourceBar,meshChoice);
                textureButton = button("Texture…",cast(Callback)&openModel,2);
                add(sourceBar,textureButton);
                gtk_widget_set_sensitive(meshChoice,0);
                gtk_widget_set_sensitive(textureButton,0);
            }
            auto canvas = gtk_drawing_area_new();
            canvases[side] = canvas;
            gtk_widget_set_size_request(canvas,320,240);
            gtk_widget_add_events(canvas,(1<<2)|(1<<8)|(1<<9)|(1<<13)|(1<<21)|(1<<23));
            on(canvas,"draw",cast(Callback)&draw,side);
            on(canvas,"button-press-event",cast(Callback)&press,side);
            on(canvas,"button-release-event",cast(Callback)&release,side);
            on(canvas,"motion-notify-event",cast(Callback)&motion,side);
            on(canvas,"leave-notify-event",cast(Callback)&leave,side);
            on(canvas,"scroll-event",cast(Callback)&scroll,side);
            add(pane,canvas,true);
        }
        auto controls = box(0,6);
        add(root,controls);
        foreach (i; 0 .. 3)
        {
            steps[i] = button(landmarks[i],cast(Callback)&chooseStep,i);
            add(controls,steps[i]);
        }
        add(controls,button("Clear picks",cast(Callback)&clearPicks));
        flipTip=gtk_check_button_new_with_label("Flip tip");
        flipFace=gtk_check_button_new_with_label("Flip face");
        foreach(w;[flipTip,flipFace])
        {
            add(controls,w);
            on(w,"toggled",cast(Callback)&flipWeapon);
        }
        auto wire = gtk_check_button_new_with_label("Donor overlay");
        on(wire,"toggled",cast(Callback)&toggleWire);
        gtk_box_pack_end(controls,wire,0,0,0);
        status = label("","status");
        add(root,status);
        add(root,label("Click a surface to pick its highlighted vertex   ·   Right drag to orbit   ·   Middle drag to pan   ·   Scroll to zoom   ·   Gold numbers are enchant slots"));
        update();
    }

    void open(int side, string path, string texture = "",size_t[] sectionIds=null)
    {
        auto m3 = path.toLower.endsWith(".m3");
        auto model = new Weapon(path,side==1,m3 ? section : 0,m3 ? scale : 1,texture,sectionIds);
        if (!side)
        {
            settingSection = true;
            scope(exit) settingSection = false;
            gtk_spin_button_set_range(meshChoice,0,model.sections ? model.sections-1 : 0);
            gtk_spin_button_set_value(meshChoice,model.section);
            gtk_widget_set_sensitive(meshChoice,model.sections>1 && model.sectionIds.length<=1);
            gtk_widget_set_sensitive(textureButton,1);
        }
        session.weapons[side] = model;
        session.picks[side][] = -1;
        session.active = 0;
        session.refresh();
        hover[side] = -1;
        frame();
        views[side].dirty = true;
        auto name = baseName(path);
        if(model.sectionIds.length>1) name~=format(" · %s meshes",model.sectionIds.length);
        gtk_label_set_text(filenames[side],name.toStringz);
        gtk_widget_set_tooltip_text(filenames[side],model.path.toStringz);
        update();
    }

    void frame()
    {
        auto reference=session.weapons[1];
        foreach(i,view;views)
        {
            auto model=session.valid ? reference : session.weapons[i];
            if(model) view.camera.frame(model.positions);
            view.dirty=true;
        }
    }

    void clearDonor()
    {
        manualDonor=false;
        session.weapons[1]=null;
        session.picks[1][]=-1;
        session.refresh();
        hover[1]=-1;
        frame();
        gtk_label_set_text(filenames[1],"Select a Wrath donor");
        gtk_widget_set_tooltip_text(filenames[1],null);
        update();
    }

    void update()
    {
        foreach (i; 0 .. 3)
        {
            auto a = session.picks[0][i], b = session.picks[1][i];
            auto text = format("%s   %s / %s", landmarks[i], a<0 ? "—" : a.to!string, b<0 ? "—" : b.to!string);
            gtk_button_set_label(steps[i],text.toStringz);
            gtk_widget_set_name(steps[i],i == session.active ? "current" : "step");
        }
        gtk_widget_set_sensitive(copy,session.valid);
        foreach(widget;[flipTip,flipFace]) gtk_widget_set_sensitive(widget,session.valid && !session.complete);
        string info;
        if (session.problem.length) info = session.problem ~ ". Select a landmark and pick it again.";
        else if (!session.weapons[0] || !session.weapons[1]) info = "Open a custom weapon and a Wrath donor to fit their enchant points.";
        else if (session.complete) info = "Landmark fit ready. Select any landmark to adjust it.";
        else info = "Aligned to donor   ·   Pick the " ~ landmarks[session.active].toLower ~
            (session.picks[0][session.active] < 0 && session.picks[1][session.active] < 0 ? " on each weapon." :
             session.picks[0][session.active] < 0 ? " on the custom weapon." : " on the donor weapon.");
        message(info);
        foreach(i,canvas;canvases) { views[i].dirty=true; gtk_widget_queue_draw(canvas); }
    }

    void message(string text) { gtk_label_set_text(status,text.toStringz); }

    void paint(int side, Cairo cr)
    {
        auto view = views[side], model = session.weapons[side];
        view.render(model,gtk_widget_get_allocated_width(canvases[side]),gtk_widget_get_allocated_height(canvases[side]),side==1);
        auto surface = cairo_image_surface_create_for_data(cast(ubyte*)view.pixels.ptr,0,view.width,view.height,view.width*4);
        cairo_set_source_surface(cr,surface,0,0);
        cairo_paint(cr);
        cairo_surface_destroy(surface);
        if (!model) return;
        if (!side && showWire && session.valid)
        {
            auto donor = session.weapons[1];
            Point[] projected;
            projected.length = donor.positions.length;
            foreach (i,p; donor.positions) projected[i] = view.projection.project(p);
            cairo_set_source_rgba(cr,0.96,0.78,0.44,0.29);
            cairo_set_line_width(cr,0.7);
            for (size_t t = 0; t < donor.triangles.length; t += 3)
            {
                auto p = projected[donor.triangles[t]];
                cairo_move_to(cr,p.x,p.y);
                foreach (j; 1 .. 3)
                {
                    p = projected[donor.triangles[t+j]];
                    cairo_line_to(cr,p.x,p.y);
                }
                cairo_close_path(cr);
            }
            cairo_stroke(cr);
        }
        if (side || session.valid)
        {
            auto sockets = session.weapons[1].sockets;
            foreach (i, id; sockets.lookup[0 .. min(5,$)])
            {
                if (id == ushort.max) continue;
                auto p = sockets.records[id].position;
                marker(cr,view.projection.project(p),i.to!string,true);
            }
        }
        foreach (i, id; session.picks[side])
            if (id>=0) marker(cr,view.points[id],landmarks[i],false);
        if (hover[side]>=0)
        {
            auto p = view.points[hover[side]];
            cairo_set_source_rgb(cr,1,1,1);
            cairo_set_line_width(cr,1.5);
            cairo_arc(cr,p.x,p.y,8,0,2*PI);
            cairo_stroke(cr);
        }
    }
}

private void marker(Cairo cr, Point p, string text, bool socket)
{
    cairo_set_source_rgb(cr,0.08,0.12,0.16);
    cairo_arc(cr,p.x,p.y,socket ? 5 : 6,0,2*PI);
    cairo_fill(cr);
    cairo_set_source_rgb(cr,socket ? 1 : 0.39,socket ? 0.78 : 1,socket ? 0.29 : 0.86);
    cairo_arc(cr,p.x,p.y,socket ? 3.8 : 4.5,0,2*PI);
    cairo_fill(cr);
    cairo_select_font_face(cr,"Sans",0,1);
    cairo_set_font_size(cr,13);
    // Opposite label baselines keep a landmark and socket at the same vertex legible.
    auto y = p.y + (socket ? -7 : 16);
    cairo_move_to(cr,p.x+7,y+1);
    cairo_set_source_rgb(cr,0.08,0.12,0.16);
    cairo_show_text(cr,text.toStringz);
    cairo_move_to(cr,p.x+7,y);
    cairo_set_source_rgb(cr,socket ? 1 : 0.59,socket ? 0.84 : 1,socket ? 0.42 : 0.9);
    cairo_show_text(cr,text.toStringz);
}

extern(C) private void openArmor(Widget,void*) { showArmor(false,defaultLibrary()); }
extern(C) private void quit(Widget,void*) { gtk_main_quit(); }
private App fitterFor(Widget w)
{
    while (w)
    {
        if (auto owner = g_object_get_data(w, "wswrath-fitter")) return cast(App)owner;
        w = gtk_widget_get_parent(w);
    }
    return app;
}
extern(C) private int draw(Widget w,Cairo cr,void* data) { auto app = fitterFor(w); app.paint(tag(data),cr); return 1; }
extern(C) private void chooseStep(Widget w,void* data) { auto app = fitterFor(w); app.session.active = tag(data); app.update(); }
extern(C) private void clearPicks(Widget w,void*)
{
    auto app = fitterFor(w);
    foreach (ref side; app.session.picks) side[] = -1;
    app.session.active = 0;
    app.session.refresh();
    app.update();
}
extern(C) private void toggleWire(Widget w,void*)
{
    auto app = fitterFor(w);
    app.showWire = gtk_toggle_button_get_active(w)!=0;
    gtk_widget_queue_draw(app.canvases[0]);
}
extern(C) private void flipWeapon(Widget w,void*)
{
    auto app=fitterFor(w);
    app.session.flipTip=gtk_toggle_button_get_active(app.flipTip)!=0;
    app.session.flipFace=gtk_toggle_button_get_active(app.flipFace)!=0;
    app.session.refresh(); app.update();
}
extern(C) private void resetCamera(Widget w,void*)
{
    auto app = fitterFor(w);
    app.frame();
    app.update();
}
extern(C) private void copyFit(Widget w,void*)
{
    auto app = fitterFor(w);
    auto custom = app.session.weapons[0];
    string[] options;
    if (custom.sections) options = [custom.section.to!string, format("%.9g",custom.scale)];
    options ~= "--donor=" ~ app.session.weapons[1].path;
    if(custom.sectionIds.length>1)
    {
        import std.algorithm : map;
        import std.array : join;
        options~="--meshes="~custom.sectionIds.map!(i=>i.to!string).join(",");
    }
    options~="--orient-to-donor";
    if(app.session.complete) options ~= app.session.anchorArgument();
    else
    {
        if(app.session.flipTip) options~="--flip-tip";
        if(app.session.flipFace) options~="--flip-face";
    }
    auto args = escapeShellCommand(options);
    auto clip = gtk_clipboard_get(gdk_atom_intern_static_string("CLIPBOARD"));
    gtk_clipboard_set_text(clip,args.toStringz,-1);
    gtk_clipboard_store(clip);
    writeln(args);
    app.message("Copied fit arguments. Paste after the weapon name in wswrath weapon.");
}
extern(C) private void openModel(Widget w,void* data)
{
    auto app = fitterFor(w);
    auto side = tag(data);
    auto title = side==2 ? "Open diffuse texture" : side ? "Open donor weapon" : "Open custom weapon";
    auto dlg = gtk_file_chooser_dialog_new(title.ptr,app.window,0,
                                            "_Cancel".ptr,-6,"_Open".ptr,-3,cast(char*)null);
    scope(exit) gtk_widget_destroy(dlg);
    auto filter = gtk_file_filter_new();
    gtk_file_filter_set_name(filter,side==2 ? "Diffuse texture" : side ? "Wrath model" : "Weapon models");
    if (side==2)
    {
        gtk_file_filter_add_pattern(filter,"*.[tT][eE][xX]");
        gtk_file_filter_add_pattern(filter,"*.[bB][lL][pP]");
    }
    else
    {
        gtk_file_filter_add_pattern(filter,"*.[mM]2");
        if (!side) gtk_file_filter_add_pattern(filter,"*.[mM]3");
    }
    gtk_file_chooser_add_filter(dlg,filter);
    if (gtk_dialog_run(dlg)!=-3) return;
    auto path = gtk_file_chooser_get_filename(dlg);
    if (!path) return;
    scope(exit) g_free(path);
    try
    {
        if (side==2)
        {
            app.session.weapons[0].setTexture(path.fromStringz.idup);
            app.views[0].dirty = true;
            app.update();
        }
        else
        {
            auto previous = app.section;
            if (!side) app.section = 0;
            scope(failure) app.section = previous;
            app.open(side,path.fromStringz.idup);
            if(side) { app.manualDonor=true; if(app.onManualDonor) app.onManualDonor(); }
        }
    }
    catch (Exception e) { app.message(e.msg); }
}
extern(C) private void changeSection(Widget spin,void*)
{
    auto app = fitterFor(spin);
    if (app.settingSection) return;
    auto model = app.session.weapons[0];
    if (!model || !model.sections) return;
    app.section = gtk_spin_button_get_value_as_int(spin);
    try { app.open(0,model.path,model.textureFile); }
    catch (Exception e)
    {
        app.section = model.section;
        app.settingSection = true;
        gtk_spin_button_set_value(spin,model.section);
        app.settingSection = false;
        app.message(e.msg);
    }
}
extern(C) private int press(Widget w,void* event,void* data)
{
    auto app = fitterFor(w);
    int side = tag(data);
    uint key;
    double x,y;
    gdk_event_get_button(event,&key);
    gdk_event_get_coords(event,&x,&y);
    auto v = app.views[side];
    if (key==1)
    {
        auto model = app.session.weapons[side];
        v.render(model,gtk_widget_get_allocated_width(w),gtk_widget_get_allocated_height(w),side==1);
        auto id = v.pick(model,x,y);
        if (id>=0) { app.session.select(side,id); app.update(); }
    }
    else if (key==2 || key==3)
    {
        app.dragSide=side; app.dragButton=key; app.lastX=x; app.lastY=y;
    }
    return 1;
}
extern(C) private int release(Widget w,void*,void*) { auto app = fitterFor(w); app.dragSide = -1; return 1; }
extern(C) private int motion(Widget w,void* event,void* data)
{
    auto app = fitterFor(w);
    int side = tag(data);
    double x,y;
    gdk_event_get_coords(event,&x,&y);
    auto v = app.views[side];
    if (app.dragSide==side)
    {
        double dx=x-app.lastX, dy=y-app.lastY;
        if (app.dragButton==3)
        {
            v.camera.yaw += dx*0.012;
            v.camera.pitch = clamp(v.camera.pitch+dy*0.012,-PI/2,PI/2);
        }
        else { v.camera.panX+=dx; v.camera.panY+=dy; }
        app.lastX=x; app.lastY=y;
        if(app.session.valid)
        {
            app.views[1-side].camera=v.camera; app.views[1-side].dirty=true;
            gtk_widget_queue_draw(app.canvases[1-side]);
        }
        v.dirty=true;
        app.hover[side]=-1;
    }
    else
    {
        if (v.dirty) return 1;
        auto id=v.pick(app.session.weapons[side],x,y);
        if (app.hover[side]==id) return 1;
        app.hover[side]=id;
    }
    gtk_widget_queue_draw(w);
    return 1;
}
extern(C) private int leave(Widget w,void*,void* data)
{
    auto app = fitterFor(w);
    app.hover[tag(data)]=-1;
    gtk_widget_queue_draw(w);
    return 0;
}
extern(C) private int scroll(Widget w,void* event,void* data)
{
    auto app = fitterFor(w);
    int direction;
    double dx=0,dy=0;
    if (!gdk_event_get_scroll_direction(event,&direction)) return 0;
    if (direction==0) dy=-1;
    else if (direction==1) dy=1;
    else if (!gdk_event_get_scroll_deltas(event,&dx,&dy)) return 0;
    auto v=app.views[tag(data)];
    v.camera.zoom=clamp(v.camera.zoom*exp(-dy*0.16),0.1,24.0);
    if(app.session.valid)
    {
        auto other=1-tag(data);
        app.views[other].camera=v.camera; app.views[other].dirty=true;
        gtk_widget_queue_draw(app.canvases[other]);
    }
    v.dirty=true;
    app.hover[tag(data)]=-1;
    gtk_widget_queue_draw(w);
    return 1;
}

int main(string[] args)
{
    try
    {
        if(args.length>=2 && args[1]=="port") { port(args[1..$]); return 0; }
        if (args.length>=2 && args[1]=="--prepare-characters")
        {
            enforce(args.length==3 || args.length==4,usage);
            auto root=args.length==4 ? args[3] : defaultLibrary();
            prepareCharacters(args[2],root);
            writeln("Character library ready at ",root);
            return 0;
        }
        if (args.length == 1 || args[1] == "--items")
        {
            string query;
            if (args.length>1) args=args[1..$];
            getopt(args,config.caseSensitive,"search",&query);
            enforce(args.length <= 2, usage);
            enforce(gtk_init_check(null,null) != 0, "Cannot open a GTK display");
            applyViewerStyle();
            showItemBrowser(true, args.length == 2 ? args[1] : null,query);
            gtk_main();
            return 0;
        }
        if (args.length>=2 && args[1]=="--armor")
        {
            string library=defaultLibrary(),stage,job,slot="Helmet";
            int displayId;
            args=args[1..$];
            getopt(args,config.caseSensitive,"characters",&library,"stage",&stage,"port",&job,"slot",&slot,"display",&displayId);
            enforce(args.length==1 && displayId>=0 && (!displayId || stage.length),usage);
            enforce(!job.length || !stage.length,"Choose a port folder or individual stage");
            auto slotId = armorSlot(slot);
            enforce(gtk_init_check(null,null)!=0,"Cannot open a GTK display");
            applyViewerStyle();
            showArmor(true,library,stage,displayId,slotId,job);
            gtk_main();
            return 0;
        }
        string texture, anchors;
        size_t section = 0;
        float scale = 1;
        if (args.length==2 && args[1]=="--help") { writeln(usage); return 0; }
        getopt(args,config.caseSensitive,"mesh",&section,"scale",&scale,"texture",&texture,"anchors",&anchors);
        enforce(args.length >= 1 && args.length <= 3,usage);
        enforce(gtk_init_check(null,null)!=0,"Cannot open a GTK display");
        applyViewerStyle();
        app = new App(section,scale);
        if (args.length>=2) app.open(0,args[1],texture);
        if (args.length==3) app.open(1,args[2]);
        if (anchors !is null)
        {
            enforce(args.length==3, "Restoring anchors requires both model paths");
            auto ids = anchors.split(",");
            enforce(ids.length==6, "Expected six anchor indices");
            foreach (i, id; ids)
            {
                auto index = id.to!int;
                enforce(index>=0 && index<app.session.weapons[i/3].positions.length, "Anchor index out of range");
                app.session.picks[i/3][i%3] = index;
            }
            app.session.refresh();
            enforce(app.session.valid,app.session.problem);
            app.update();
        }
        gtk_widget_show_all(app.window);
        gtk_main();
        return 0;
    }
    catch (Exception e) { stderr.writeln("wswrath-viewer: ",e.msg); return 1; }
}
