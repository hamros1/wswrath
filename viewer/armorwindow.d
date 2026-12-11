module armorwindow;

import itembrowser;
import animation, armorscene, mesh, nativegui, viewport, viewcontrols;
import std.algorithm : clamp, min;
import std.conv : to;
import std.file : exists;
import std.format : format;
import std.math : PI, exp;
import std.path : absolutePath, baseName;
import std.string : fromStringz, join, toStringz;

private ArmorWindow activeWindow;

void showArmor(bool standalone,string library,string stage="",int displayId=0,int slotId=headSlot,string job="")
{
    if (activeWindow) { gtk_window_present(activeWindow.window); return; }
    if(job.length) { import std.path : buildPath; stage=buildPath(job,"stage"); }
    activeWindow=new ArmorWindow(standalone,library,stage);
    activeWindow.initialize(displayId,slotId,job);
}

private Widget combo(Widget parent,string caption,const(string)[] names,int initial)
{
    add(parent,label(caption));
    auto w=gtk_combo_box_text_new();
    foreach (name; names) gtk_combo_box_text_append_text(w,name.toStringz);
    gtk_combo_box_set_active(w,initial);
    add(parent,w);
    return w;
}

private class ArmorWindow
{
    Widget window,canvas,raceBox,sexBox,clipBox,slotBox,idBox,slider,playButton,checkBox;
    Widget status,equipped,stageButton,timeLabel,clipLabel;
    ArmorScene model;
    Viewport view;
    ItemLook[slots.length] looks;
    string library,stage;
    bool standalone,playing,updating,check;
    uint timer,time;
    long lastTime;
    uint drag;
    double mouseX,mouseY;

    this(bool standalone,string library,string stage)
    {
        this.standalone=standalone;
        this.library=library;
        this.stage=stage;
        view=new Viewport;
        window=gtk_window_new(0);
        gtk_window_set_title(window,"Armor preview · WildStar to Wrath");
        gtk_window_set_default_size(window,1040,750);
        on(window,"destroy",cast(Callback)&armorUiClosed);
        auto root=box(1,8);
        gtk_container_set_border_width(root,14);
        gtk_container_add(window,root);
        auto header=box(0,8);
        add(root,header);
        add(header,label("Armor preview","heading"),true);
        add(header,button("WildStar items…",cast(Callback)&browseWildStar));
        add(header,button("Character library…",cast(Callback)&armorUiFolder,0));
        stageButton=button("Staging folder…",cast(Callback)&armorUiFolder,1);
        add(header,stageButton);
        auto selectors=box(0,8);
        add(root,selectors);
        raceBox=combo(selectors,"Race",raceLabels,0);
        sexBox=combo(selectors,"Model",sexes,0);
        clipBox=combo(selectors,"Motion",motionNames,0);
        foreach (widget; [raceBox,sexBox,clipBox]) on(widget,"changed",cast(Callback)&armorUiCharacterchanged);
        add(selectors,button("Reset view",cast(Callback)&armorUiReset));
        auto equipment=box(0,8);
        add(root,equipment);
        slotBox=combo(equipment,"Slot",slots,headSlot);
        add(equipment,label("Display ID"));
        idBox=gtk_spin_button_new_with_range(1,int.max,1);
        add(equipment,idBox);
        add(equipment,button("Equip",cast(Callback)&armorUiEquip));
        add(equipment,button("Remove",cast(Callback)&armorUiRemoveitem));
        checkBox=gtk_check_button_new_with_label("Highlight intersections");
        on(checkBox,"toggled",cast(Callback)&armorUiCheckchanged);
        gtk_box_pack_end(equipment,checkBox,0,0,0);
        equipped=label("Equipped items");
        gtk_label_set_ellipsize(equipped,3);
        add(root,equipped);
        canvas=gtk_drawing_area_new();
        gtk_widget_set_size_request(canvas,460,260);
        gtk_widget_add_events(canvas,(1<<2)|(1<<8)|(1<<9)|(1<<21)|(1<<23));
        on(canvas,"draw",cast(Callback)&armorUiDraw);
        on(canvas,"button-press-event",cast(Callback)&armorUiPress);
        on(canvas,"button-release-event",cast(Callback)&armorUiRelease);
        on(canvas,"motion-notify-event",cast(Callback)&armorUiMove);
        on(canvas,"scroll-event",cast(Callback)&armorUiScroll);
        add(root,canvas,true);
        auto playback=box(0,10);
        add(root,playback);
        playButton=button("Play",cast(Callback)&armorUiToggleplay);
        add(playback,playButton);
        slider=gtk_scale_new_with_range(0,0,1000,1);
        gtk_scale_set_draw_value(slider,0);
        on(slider,"value-changed",cast(Callback)&armorUiScrub);
        add(playback,slider,true);
        timeLabel=label("0 ms");
        add(playback,timeLabel);
        clipLabel=label("");
        add(root,clipLabel);
        status=label("Choose a character library to preview armor.");
        gtk_label_set_ellipsize(status,3);
        add(root,status);
        add(root,label("Drag to orbit   ·   Middle drag to pan   ·   Scroll to zoom   ·   Drag the timeline to pause and inspect a pose"));
    }

    void initialize(int displayId,int slotId,string job)
    {
        gtk_combo_box_set_active(slotBox,slotId);
        if (stage.length) gtk_widget_set_tooltip_text(stageButton,stage.toStringz);
        if (displayId) gtk_spin_button_set_value(idBox,displayId);
        try
        {
            if(job.length)
            {
                import donors : weaponTypes;
                import std.file : readText;
                import std.path : buildPath;
                import std.json : parseJSON;
                import std.algorithm : any;
                import std.exception : enforce;
                auto manifest=parseJSON(readText(buildPath(job,"manifest.json")));
                auto variant=manifest["variant"].str;
                updating=true;
                foreach(r,code;raceCodes) if(variant==code~"M" || variant==code~"F")
                {
                    gtk_combo_box_set_active(raceBox,cast(int)r);
                    gtk_combo_box_set_active(sexBox,variant[2]=='F');
                }
                updating=false;
                bool equipped;
                foreach(piece;manifest["pieces"].array)
                {
                    auto slot=piece["slot"].str;
                    if(weaponTypes.any!(t=>t.name==slot)) continue;
                    auto index=armorSlot(slot);
                    if(!looks[index]) looks[index]=new ItemLook(stage,piece["display"].integer.to!uint);
                    equipped=true;
                }
                enforce(equipped,"This port contains weapons only. Open the staged weapon M2 in the weapon viewer.");
            }
            if (displayId) looks[slotId]=new ItemLook(stage,displayId);
            reload(library,looks,true);
        }
        catch (Exception e) { message(e.msg); }
        gtk_widget_show_all(window);
        timer=g_timeout_add(40,&armorUiTick,null);
    }

    void message(string s)
    {
        gtk_label_set_text(status,s.toStringz);
        gtk_widget_set_tooltip_text(status,s.toStringz);
    }

    void reload(string root,ItemLook[slots.length] next,bool reframe)
    {
        auto r=gtk_combo_box_get_active(raceBox), s=gtk_combo_box_get_active(sexBox);
        auto clip=gtk_combo_box_get_active(clipBox);
        auto candidate=new ArmorScene(root,r,s,clip,next);
        model=candidate; looks=next; library=root;
        if (reframe) frame();
        time%=model.motion.duration;
        lastTime=g_get_monotonic_time();
        string[] names;
        foreach (i,item; looks) if (item) names~=slots[i]~" "~item.id.to!string;
        gtk_label_set_text(equipped,(names.length ? names.join("    ·    ") : "No armor equipped").toStringz);
        message(model.missing.length ? "Unavailable on this model: "~model.missing.join(", ") :
                "Previewing "~raceLabels[r]~" "~sexes[s]~".");
        updatePose();
    }

    void frame()
    {
        view.camera.frame(model.bind);
        view.camera.yaw=PI/2+0.22; // face the front (+X) of the character
        view.camera.pitch=0.07;
    }

    void updatePose()
    {
        model.pose(time,check);
        updating=true;
        gtk_range_set_value(slider,1000.0*time/model.motion.duration);
        updating=false;
        gtk_label_set_text(timeLabel,format("%d / %d ms",time,model.motion.duration).toStringz);
        auto caption=check ? format("Armor triangles crossing the visible body: %d",model.crossingCount) : "";
        gtk_label_set_text(clipLabel,caption.toStringz);
        gtk_widget_queue_draw(canvas);
    }

    void stop()
    {
        playing=false;
        gtk_button_set_label(playButton,"Play");
    }

    void paint(Cairo cr)
    {
        view.begin(gtk_widget_get_allocated_width(canvas),gtk_widget_get_allocated_height(canvas));
        if (model) model.renderParts((part,tint)=>view.drawModel(part,tint));
        auto image=cairo_image_surface_create_for_data(cast(ubyte*)view.pixels.ptr,0,view.width,view.height,4*view.width);
        cairo_set_source_surface(cr,image,0,0);
        cairo_paint(cr);
        cairo_surface_destroy(image);
        if (model && check && model.crossingCount)
        {
            cairo_set_source_rgba(cr,1,0.2,0.20,0.85);
            cairo_set_line_width(cr,1.3);
            model.contacts((a,b,c)
            {
                auto p=view.projection.project(a),q=view.projection.project(b),r=view.projection.project(c);
                cairo_move_to(cr,p.x,p.y); cairo_line_to(cr,q.x,q.y);
                cairo_line_to(cr,r.x,r.y); cairo_close_path(cr);
            });
            cairo_stroke(cr);
        }
    }
}

private extern(C) void armorUiClosed(Widget,void*)
{
    if (activeWindow.timer) g_source_remove(activeWindow.timer);
    if (activeWindow.standalone) gtk_main_quit();
    activeWindow=null;
}

private extern(C) void armorUiFolder(Widget,void* data)
{
    auto a=activeWindow;
    bool staging=tag(data)!=0;
    auto dlg=gtk_file_chooser_dialog_new(staging ? "Choose armor staging folder" : "Choose folder containing Character",
                                        a.window,2,"_Cancel".ptr,-6,"_Open".ptr,-3,cast(char*)null);
    scope(exit) gtk_widget_destroy(dlg);
    if (gtk_dialog_run(dlg)!=-3) return;
    auto filename=gtk_file_chooser_get_filename(dlg);
    if (!filename) return;
    scope(exit) g_free(filename);
    auto path=filename.fromStringz.idup;
    try
    {
        if (staging)
        {
            if (!asset(path,"DBFilesClient/ItemDisplayInfo.dbc").exists)
                throw new Exception("Staging folder needs DBFilesClient/ItemDisplayInfo.dbc");
            a.stage=path;
            gtk_widget_set_tooltip_text(a.stageButton,path.toStringz);
            a.message("Selected "~baseName(path)~". Choose a slot and display ID, then Equip.");
        }
        else a.reload(path,a.looks,true);
    }
    catch (Exception e) { a.message(e.msg); }
}

private extern(C) void armorUiCharacterchanged(Widget w,void*)
{
    auto a=activeWindow;
    if (!a || a.updating) return;
    try
    {
        if (w==a.clipBox && a.model)
        {
            a.model.selectMotion(gtk_combo_box_get_active(w));
            a.time=0; a.lastTime=g_get_monotonic_time(); a.updatePose();
        }
        else a.reload(a.library,a.looks,true);
    }
    catch (Exception e)
    {
        if (a.model)
        {
            a.updating=true;
            gtk_combo_box_set_active(a.raceBox,cast(int)a.model.race);
            gtk_combo_box_set_active(a.sexBox,cast(int)a.model.sex);
            gtk_combo_box_set_active(a.clipBox,cast(int)a.model.animation);
            a.updating=false;
        }
        a.message(e.msg);
    }
}

private extern(C) void armorUiEquip(Widget,void*)
{
    auto a=activeWindow;
    try
    {
        if (!a.stage.length) throw new Exception("Choose the staging folder containing the exported armor.");
        auto next=a.looks;
        auto slot = gtk_combo_box_get_active(a.slotBox);
        if (slot == offhandSlot) next[shieldSlot] = null;
        if (slot == shieldSlot) next[offhandSlot] = null;
        next[slot]=new ItemLook(a.stage,gtk_spin_button_get_value_as_int(a.idBox));
        a.reload(a.library,next,!a.model);
    }
    catch (Exception e) { a.message(e.msg); }
}

private extern(C) void armorUiRemoveitem(Widget,void*)
{
    auto a=activeWindow;
    auto next=a.looks;
    next[gtk_combo_box_get_active(a.slotBox)]=null;
    try { a.reload(a.library,next,!a.model); }
    catch (Exception e) { a.message(e.msg); }
}

private extern(C) void armorUiCheckchanged(Widget w,void*)
{
    auto a=activeWindow;
    a.check=gtk_toggle_button_get_active(w)!=0;
    if (a.model) a.updatePose();
}
private extern(C) void armorUiToggleplay(Widget,void*)
{
    auto a=activeWindow;
    if (!a.model) return;
    if (a.playing) a.stop();
    else { a.playing=true; a.lastTime=g_get_monotonic_time(); gtk_button_set_label(a.playButton,"Pause"); }
}
private extern(C) int armorUiTick(void*)
{
    auto a=activeWindow;
    if (!a) return 0;
    if (a.playing)
    {
        auto now=g_get_monotonic_time();
        a.time=cast(uint)((a.time+(now-a.lastTime)/1000)%a.model.motion.duration);
        a.lastTime=now; a.updatePose();
    }
    return 1;
}
private extern(C) void armorUiScrub(Widget w,void*)
{
    auto a=activeWindow;
    if (a.updating || !a.model) return;
    a.stop();
    a.time=min(a.model.motion.duration-1,cast(uint)(gtk_range_get_value(w)*a.model.motion.duration/1000));
    a.updatePose();
}
private extern(C) int armorUiDraw(Widget,Cairo cr,void*) { activeWindow.paint(cr); return 1; }
private extern(C) void armorUiReset(Widget,void*) { auto a=activeWindow; if (a.model) a.frame(); gtk_widget_queue_draw(a.canvas); }
private extern(C) int armorUiPress(Widget,void* event,void*)
{
    auto a=activeWindow;
    gdk_event_get_button(event,&a.drag); gdk_event_get_coords(event,&a.mouseX,&a.mouseY); return 1;
}
private extern(C) int armorUiRelease(Widget,void*,void*) { activeWindow.drag=0; return 1; }
private extern(C) int armorUiMove(Widget w,void* event,void*)
{
    auto a=activeWindow;
    if (!a.drag) return 0;
    double x,y; gdk_event_get_coords(event,&x,&y);
    auto dx=x-a.mouseX,dy=y-a.mouseY;
    if (a.drag==2) { a.view.camera.panX+=dx; a.view.camera.panY+=dy; }
    else { a.view.camera.yaw+=dx*0.012; a.view.camera.pitch=clamp(a.view.camera.pitch+dy*0.012,-PI/2,PI/2); }
    a.mouseX=x; a.mouseY=y; gtk_widget_queue_draw(w); return 1;
}
private extern(C) int armorUiScroll(Widget w,void* event,void*)
{
    int direction; double dx=0,dy=0;
    if (!gdk_event_get_scroll_direction(event,&direction)) return 0;
    if (direction==0) dy=-1; else if (direction==1) dy=1;
    else if (!gdk_event_get_scroll_deltas(event,&dx,&dy)) return 0;
    auto a=activeWindow;
    a.view.camera.zoom=clamp(a.view.camera.zoom*exp(-dy*0.16),0.1,24.0);
    gtk_widget_queue_draw(w); return 1;
}
