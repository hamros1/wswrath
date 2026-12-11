module itembrowser;

import donors, donorarchive, outfit;
import equipmentart : BodyTarget, prepare;
import motionfit : taurenHeavyPlate;
import animation : motionNames;
import armorscene, bodyfit, materials;
import weaponviewer : App;
import binaryio, diffuse, itemcatalog, mesh, nativegui, scene, viewport, viewcontrols;
import std.algorithm : any, canFind, clamp, endsWith, min, max;
import std.conv : to;
import std.digest : toHexString;
import std.exception : enforce;
import std.file : exists, mkdirRecurse, rename, thisExePath, write;
import std.format : format;
import std.math : PI, exp;
import std.path : baseName, buildPath, expandTilde, stripExtension;
import std.process : environment;
import std.string : join, fromStringz, toLower, toStringz, strip;
import std.uuid : randomUUID;

private Browser browser;
private enum pageSize = 60;

void showItemBrowser(bool standalone = false, string patch = null, string initialSearch = null)
{
    if (browser) { gtk_window_present(browser.window); return; }
    browser = new Browser(standalone);
    if (initialSearch.length) gtk_entry_set_text(browser.query,initialSearch.toStringz);
    gtk_widget_show_all(browser.window);
    if (!patch.length) patch = environment.get("WSWRATH_PATCH", expandTilde("~/Downloads/Patch"));
    if (buildPath(patch, "ClientData.index").exists || standalone)
        browser.load(patch);
}

extern(C) void browseWildStar(Widget, void*) { showItemBrowser(); }

private class Browser
{
    bool standalone, updating, dragging;
    Widget window, query, filter, list, rangeLabel, previous, next, details, variants, section;
    Widget canvas, status, copyPaths, category, group, gearView, fitMode, race, sex, size, lift;
    Widget unique, donorLine, donorText, donorType, copyDonor;
    string[] visibleSets;
    size_t[size_t] copies;
    Widget showSet, dyeChannel, dyeChoice, normalToggle, animateToggle, bodyControls, materialControls;
    App weaponFit;
    BrowserOutfit outfit;
    Widget equipSet, outfitBar, equippedNames, motion, play, adjustments, actions;
    bool playing, previousFit;
    long motionStarted;
    uint poseTime;

    DonorLibrary library;
    string donorError,donorContext;
    DonorMatch currentDonor;
    Widget shell,focus,portButton;

    ArmorScene body;
    BodyProfile targetProfile;
    uint bodySlot;
    uint[3] bodyGroups;
    BodyProfile[string] profiles;
    bool bodyVisible, weaponVisible;
    uint timer;
    SourceItem selectedItem;
    string basePath, dyePath, normalPath, exportPath, exportNormal, exportGlow;
    string[] embeddedTextures;
    Vec3 delegate(Vec3) currentFit;
    BodyTarget plateTarget;
    size_t[] bakedSections;
    Widget copyFitted;
    Diffuse baseColor, dyeMask, normal;
    Diffuse[string] layers;
    int[3] dyeChoices;
    WildStarItems catalog;
    size_t[] results;
    size_t page;
    SourceModel[] models;
    Weapon[] parts;
    int fittingSection;
    Bytes sourceBytes;
    Diffuse color;
    bool textured;
    string textureWarning;
    string meshPath, texPath;
    Viewport view;
    double mouseX, mouseY;

    this(bool standalone)
    {
        this.standalone = standalone;
        view = new Viewport;
        window = gtk_window_new(0);
        gtk_window_set_title(window, "WildStar items · WildStar to Wrath");
        gtk_window_set_default_size(window, 1060, 715);
        on(window, "destroy", cast(Callback)&itemsClosed);
        auto root = box(1, 8);
        gtk_container_set_border_width(root, 12);
        gtk_container_add(window, root);
        auto header = box(0, 8);
        add(root, header);
        add(header, label("WildStar items", "heading"), true);
        portButton=button("Copy port command",cast(Callback)&itemsPort);
        gtk_widget_set_sensitive(portButton,0);
        add(header,portButton);
        add(header, button("Choose Patch folder…", cast(Callback)&itemsFolder));
        add(header, button("Wrath Data…",cast(Callback)&donorFolder));
        auto filters = box(0, 8);
        add(root, filters);
        query = gtk_search_entry_new();
        gtk_entry_set_placeholder_text(query, "Search by item, WoW slot, appearance or ID");
        on(query, "search-changed", cast(Callback)&itemsSearch);
        add(filters, query, true);
        gearView=combo(filters,["All items","Raid artwork","Level 50 gear"]);
        gtk_widget_set_tooltip_text(gearView,"Browse modeled equipment by WildStar raid artwork or required level. Ranked by quality, then power.".ptr);
        on(gearView,"changed",cast(Callback)&itemsCategory);
        filter = gtk_check_button_new_with_label("With 3D models");
        gtk_toggle_button_set_active(filter, 1);
        on(filter, "toggled", cast(Callback)&itemsSearch);
        add(filters, filter);
        unique=gtk_check_button_new_with_label("Unique looks");
        gtk_toggle_button_set_active(unique,1);
        on(unique,"toggled",cast(Callback)&itemsSearch);
        add(filters,unique);
        auto navigation = box(0,6);
        add(root,navigation);
        add(navigation,label("Category"));
        category = gtk_combo_box_text_new();
        add(navigation,category);
        add(navigation,label("Armor set"));
        group = gtk_combo_box_text_new();
        add(navigation,group);
        showSet=button("Show matching set",cast(Callback)&itemsSet);
        add(navigation,showSet);
        equipSet=button("Equip set",cast(Callback)&itemsEquipSet);
        gtk_widget_set_sensitive(equipSet,0);
        add(navigation,equipSet);
        on(category,"changed",cast(Callback)&itemsCategory);
        on(group,"changed",cast(Callback)&itemsSearch);
        auto panels = box(0, 12);
        add(root, panels, true);
        auto left = box(1, 6);
        add(panels, left);
        auto scroll = gtk_scrolled_window_new(null, null);
        gtk_scrolled_window_set_policy(scroll, 2, 1);
        gtk_widget_set_size_request(scroll, 345, 250);
        add(left, scroll, true);
        list = gtk_list_box_new();
        gtk_container_add(scroll, list);
        on(list, "row-selected", cast(Callback)&itemsSelected);
        gtk_list_box_set_activate_on_single_click(list,1);
        on(list,"row-activated",cast(Callback)&itemsActivate);
        auto pages = box(0, 6);
        add(left, pages);
        previous = button("Previous", cast(Callback)&itemsPage, 0);
        next = button("Next", cast(Callback)&itemsPage, 1);
        add(pages, previous);
        rangeLabel = label("");
        add(pages, rangeLabel, true);
        add(pages, next);
        auto right = box(1, 6);
        add(panels, right, true);
        details = label("Select an item", "paneTitle");
        gtk_label_set_ellipsize(details, 3);
        add(right, details);
        variants = gtk_combo_box_text_new();
        on(variants, "changed", cast(Callback)&itemsVariant);
        add(right, variants);
        canvas = gtk_drawing_area_new();
        gtk_widget_set_size_request(canvas, 320, 250);
        gtk_widget_add_events(canvas, (1<<2)|(1<<8)|(1<<9)|(1<<21)|(1<<23));
        on(canvas, "draw", cast(Callback)&itemsDraw);
        on(canvas, "button-press-event", cast(Callback)&itemsPress);
        on(canvas, "button-release-event", cast(Callback)&itemsRelease);
        on(canvas, "motion-notify-event", cast(Callback)&itemsMove);
        on(canvas, "scroll-event", cast(Callback)&itemsScroll);
        add(right, canvas, true);
        weaponFit = new App(0,1,right,window);
        gtk_widget_show_all(weaponFit.panel);
        gtk_widget_set_no_show_all(weaponFit.panel,1);
        gtk_widget_set_visible(weaponFit.panel,0);
        fitMode = gtk_check_button_new_with_label("Fit to WoW");
        gtk_toggle_button_set_active(fitMode,1);
        add(navigation,fitMode);
        on(fitMode,"toggled",cast(Callback)&itemsRefit);
        outfitBar=box(0,6); add(right,outfitBar);
        equippedNames=label(""); gtk_label_set_ellipsize(equippedNames,3); add(outfitBar,equippedNames,true);
        add(outfitBar,button("Back to item",cast(Callback)&itemsLeaveOutfit));
        gtk_widget_show_all(outfitBar);
        gtk_widget_set_no_show_all(outfitBar,1);
        gtk_widget_set_visible(outfitBar,0);
        bodyControls = box(0,6);
        add(right,bodyControls);
        add(bodyControls,label("WoW character"));
        race = combo(bodyControls,raceLabels);
        sex = combo(bodyControls,sexes);
        adjustments=box(0,6); add(bodyControls,adjustments);
        add(adjustments,label("Size %"));
        size = gtk_spin_button_new_with_range(50,175,1);
        gtk_spin_button_set_value(size,100); add(adjustments,size);
        add(adjustments,label("Lift %"));
        lift = gtk_spin_button_new_with_range(-50,50,1); gtk_spin_button_set_value(lift,0); add(adjustments,lift);
        foreach (widget; [race,sex]) on(widget,"changed",cast(Callback)&itemsCharacter);
        foreach (widget; [size,lift]) on(widget,"value-changed",cast(Callback)&itemsRefit);
        shell=gtk_check_button_new_with_label("Show fitted mesh");
        gtk_widget_set_tooltip_text(shell,"Overlay the fitted source geometry on the baked WoW appearance.");
        add(adjustments,shell);
        on(shell,"toggled",cast(Callback)&itemsShell);
        focus=gtk_check_button_new_with_label("Focus item");
        add(adjustments,focus); on(focus,"toggled",cast(Callback)&itemsRefit);
        motion=combo(bodyControls,motionNames);
        on(motion,"changed",cast(Callback)&itemsMotion);
        play=button("Play",cast(Callback)&itemsPlay); add(bodyControls,play);
        foreach(w;[motion,play]) { gtk_widget_set_no_show_all(w,1); gtk_widget_set_visible(w,0); }
        donorLine=box(0,6); add(right,donorLine);
        string[] types=["Automatic"];
        foreach(target;weaponTypes) types~=target.name;
        donorType=combo(donorLine,types);
        on(donorType,"changed",cast(Callback)&itemsRefit);
        donorText=label("Wrath donor"); gtk_label_set_ellipsize(donorText,3); add(donorLine,donorText,true);
        copyDonor=button("Copy donor",cast(Callback)&itemsDonor); add(donorLine,copyDonor);
        weaponFit.onManualDonor=() { setDonor("Manual · "~baseName(weaponFit.session.weapons[1].path)); };
        materialControls = box(0,6);
        add(right,materialControls);
        dyeChannel = combo(materialControls,["Dye 1","Dye 2","Dye 3"]);
        dyeChoice = gtk_combo_box_text_new(); add(materialControls,dyeChoice);
        on(dyeChannel,"changed",cast(Callback)&itemsChannel);
        on(dyeChoice,"changed",cast(Callback)&itemsDye);
        normalToggle = gtk_check_button_new_with_label("Normals");
        animateToggle = gtk_check_button_new_with_label("Animate glow");
        foreach (widget; [normalToggle,animateToggle])
        {
            gtk_toggle_button_set_active(widget,1); add(materialControls,widget);
            on(widget,"toggled",cast(Callback)&itemsRefit);
        }
        actions = box(0, 6);
        add(right, actions);
        add(actions, label("Mesh"));
        section = gtk_combo_box_text_new();
        on(section, "changed", cast(Callback)&itemsSection);
        add(actions, section);
        copyPaths = button("Copy source paths", cast(Callback)&itemsCopy);

        add(actions, copyPaths);
        copyFitted=button("Copy fitted bake inputs",cast(Callback)&itemsCopyFitted);
        add(actions,copyFitted);

        add(right, label("Drag to orbit   ·   Scroll to zoom"));
        status = label("Choose the WildStar Patch folder containing ClientData.index and ClientData.archive.");
        gtk_label_set_ellipsize(status, 3);
        add(root, status);
        clearPreview();
        gtk_widget_set_sensitive(previous, 0);
        gtk_widget_set_sensitive(next, 0);
    }

    private Widget combo(Widget parent, const(string)[] labels)
    {
        auto w=gtk_combo_box_text_new();
        foreach (text; labels) gtk_combo_box_text_append_text(w,text.toStringz);
        gtk_combo_box_set_active(w,0); add(parent,w);
        return w;
    }

    void message(string text)
    {
        gtk_label_set_text(status, text.toStringz);
        gtk_widget_set_tooltip_text(status, text.toStringz);
    }

    void load(string patch)
    {
        try
        {
            auto loaded = new WildStarItems(patch);
            if(outfit) leaveOutfit(false);
            catalog = loaded;
            profiles=null;
            updating = true;
            foreach(w; [category,group,dyeChoice]) gtk_combo_box_text_remove_all(w);
            gtk_combo_box_text_append_text(category,"All items");
            foreach (c; catalog.categories) gtk_combo_box_text_append_text(category,c.toStringz);
            gtk_combo_box_text_append_text(group,"All sets");
            visibleSets=null;
            gtk_combo_box_text_append_text(dyeChoice,"Original color");
            foreach (d; catalog.dyes) gtk_combo_box_text_append_text(dyeChoice,d.name.toStringz);
            foreach(w; [category,group,dyeChoice]) gtk_combo_box_set_active(w,0);
            updating = false;
            search();
        }
        catch (Exception e) { message(e.msg); }
    }

    void search()
    {
        if (!catalog || updating) return;
        int c=gtk_combo_box_get_active(category), g=gtk_combo_box_get_active(group);
        string wanted=g>0 && g<=visibleSets.length ? visibleSets[g-1] : "";
        auto mode=cast(GearView)gtk_combo_box_get_active(gearView);
        auto matches=catalog.search(gtk_entry_get_text(query).fromStringz.idup.strip,
            gtk_toggle_button_get_active(filter)!=0,c>0 ? catalog.categories[c-1] : "", "", mode);
        auto counts=catalog.availableSets(matches);
        visibleSets=null;
        updating=true;
        gtk_combo_box_text_remove_all(group);
        gtk_combo_box_text_append_text(group,"All sets");
        int selected;
        if (mode == GearView.all)
        {
            foreach (name;catalog.sets) if (name in counts) visibleSets~=name;
        }
        else
        {
            // Present sets in the same ranked order as their best matching armor piece.
            bool[string] listed;
            foreach (index;matches) foreach (name;catalog.items[index].sets)
                if (name in counts && name !in listed) { visibleSets~=name; listed[name]=true; }
        }
        foreach (i,name;visibleSets)
        {
            gtk_combo_box_text_append_text(group,format("%s (%s)",name,counts[name]).toStringz);
            if(name==wanted) selected=cast(int)i+1;
        }
        gtk_combo_box_set_active(group,selected);
        gtk_widget_set_sensitive(group,visibleSets.length!=0);
        updating=false;
        if(selected)
        {
            size_t[] members;
            foreach (index;matches) if(catalog.items[index].sets.canFind(wanted)) members~=index;
            matches=members;
        }
        copies=null;
        results=gtk_toggle_button_get_active(unique) ? catalog.uniqueLooks(matches,copies,mode!=GearView.all) : matches;
        page = 0;
        fillPage();
    }

    void fillPage()
    {
        updating = true;
        while (auto row = gtk_list_box_get_row_at_index(list, 0)) gtk_widget_destroy(row);
        auto start = page * pageSize, end = min(start + pageSize, results.length);
        foreach (index; results[start .. end])
        {
            auto item = catalog.items[index];
            auto count=copies.get(index,0);
            string caption=item.name;
            if (gtk_combo_box_get_active(gearView)>0) caption=item.destination~" · "~caption;
            auto text = label(count>1 ? format("%s  ·  %s items",caption,count) : caption);
            gtk_label_set_ellipsize(text, 3);
            gtk_widget_set_tooltip_text(text, format("%s · %s · #%s  %s", item.name, item.type, item.id,item.gearInfo()).toStringz);
            gtk_container_add(list, text);
        }
        gtk_widget_show_all(list);
        gtk_label_set_text(rangeLabel, (results.length ?
            format("%s–%s of %s", start+1, end, results.length) : "0 matches").toStringz);
        gtk_widget_set_sensitive(previous, page > 0);
        gtk_widget_set_sensitive(next, end < results.length);
        updating = false;
        if (results.length)
        {
            // In outfit mode a row is equipped only by an explicit activation.
            // Leave it unselected so the first result is also a clear swap target.
            if(!outfit)
            {
                auto first = gtk_list_box_get_row_at_index(list, 0);
                updating = true;
                gtk_list_box_select_row(list, first);
                updating = false;
            }
            select(outfit ? -1 : 0);
        }
        else
        {
            select(-1);
            message("No matching items.");
        }
    }

    void clearPreview()
    {
        parts = null;
        sourceBytes = null;
        color = Diffuse.init;
        textured = false;
        textureWarning = null;
        meshPath = texPath = null;
        view.dirty = true;
        gtk_widget_set_visible(donorLine,0);
        currentFit=null;
        gtk_widget_set_sensitive(copyFitted,0);
        bodyVisible = weaponVisible = false;
        if (timer) { g_source_remove(timer); timer=0; }
        gtk_widget_set_visible(weaponFit.panel,0);
        gtk_widget_set_visible(canvas,1);
        gtk_widget_set_visible(bodyControls,0);
        gtk_widget_set_visible(materialControls,0);
        normal=baseColor=dyeMask=Diffuse.init;
        basePath=dyePath=normalPath=exportPath=exportNormal=exportGlow=null;
        embeddedTextures=null;
        layers=null;
        gtk_widget_set_sensitive(copyPaths, 0);
        gtk_widget_set_sensitive(section, 0);
        gtk_widget_queue_draw(canvas);
    }

    void select(int row)
    {
        if(outfit)
        {
            selectedItem=row>=0 ? catalog.items[results[page*pageSize+row]] : SourceItem.init;
            updateEquipSet();
            gtk_widget_set_sensitive(showSet,selectedItem.sets.any!(s=>catalog.sets.canFind(s)));
            return;
        }
        clearPreview();
        updating = true;
        gtk_combo_box_text_remove_all(variants);
        models = null;
        gtk_label_set_text(details, "Select an item");
        gtk_widget_set_sensitive(showSet,0);
        if (row >= 0)
        {
            auto item = catalog.items[results[page*pageSize + row]];
            if(item.id!=selectedItem.id || item.rawPath!=selectedItem.rawPath) gtk_combo_box_set_active(donorType,0);
            selectedItem=item;
            auto title = format("%s   ·   #%s   %s", item.name, item.id, item.type);
            if(item.destination.length) title ~= " · "~item.gearInfo();
            gtk_label_set_text(details, title.toStringz);
            gtk_widget_set_tooltip_text(details, title.toStringz);
            gtk_widget_set_sensitive(showSet,item.sets.length>0 && item.sets.any!(s => catalog.sets.canFind(s)));
            if (item.sets.length) gtk_widget_set_tooltip_text(showSet,item.sets[0].toStringz);
            if (item.rawPath.length) { models=[SourceModel(item.rawPath)]; gtk_label_set_text(details,item.rawPath.toStringz); }
            else if (auto look = item.display in catalog.appearances) models = look.models;
            foreach (m; models) gtk_combo_box_text_append_text(variants, baseName(m.path).toStringz);
        }
        if(row<0) selectedItem=SourceItem.init;
        updateEquipSet();
        gtk_widget_set_sensitive(variants, models.length > 1);
        gtk_widget_set_sensitive(portButton,row>=0 && selectedItem.id && models.length);
        gtk_combo_box_set_active(variants, models.length ? cast(int)preferredVariant(models,races[gtk_combo_box_get_active(race)],gtk_combo_box_get_active(sex)!=0) : -1);
        updating = false;
        if (models.length) loadVariant();
        else message("This item has no resolved standalone 3D model.");
    }

    string selectedSet()
    {
        auto g=gtk_combo_box_get_active(group);
        if(g>0 && g<=visibleSets.length) return visibleSets[g-1];
        foreach(name;selectedItem.sets) if(catalog.sets.canFind(name)) return name;
        return "";
    }

    void updateEquipSet()
    {
        auto groupName=selectedSet();
        gtk_widget_set_sensitive(equipSet,groupName.length!=0);
        auto hint=groupName.length ? "Equip "~groupName~" on the WoW character" : "Choose an armor set or a piece from a set";
        gtk_widget_set_tooltip_text(equipSet,hint.toStringz);
    }

    DonorLibrary outfitDonors()
    {
        if(!library && !donorError.length)
            try { library=new DonorLibrary(findWrathData()); } catch(Exception e) { donorError=e.msg; }
        return library;
    }

    void wearSet()
    {
        auto groupName=selectedSet();
        if(!groupName.length) return;
        auto next=outfit ? outfit : new BrowserOutfit(catalog,defaultLibrary());
        string note=next.equipSet(groupName,selectedItem,gtk_combo_box_get_active(race),
            gtk_combo_box_get_active(sex),outfitDonors());
        if(!outfit)
        {
            previousFit=gtk_toggle_button_get_active(fitMode)!=0;
            clearPreview();
            updating=true;
            gtk_toggle_button_set_active(fitMode,1);
            gtk_combo_box_set_active(motion,0);
            updating=false;
            gtk_widget_set_sensitive(fitMode,0);
            foreach(w;[variants,actions,adjustments]) gtk_widget_set_visible(w,0);
            foreach(w;[bodyControls,outfitBar,motion,play]) gtk_widget_set_visible(w,1);
        }
        outfit=next;
        gtk_widget_set_sensitive(portButton,1);
        refreshOutfit(true);
        message(note.length ? note : groupName~" equipped. Click an armor piece to swap its slot.");
    }

    void refreshOutfit(bool frame)
    {
        string[] names;
        foreach(i,item;outfit.worn) if(item.id) names~=slots[i]~" · "~item.name;
        auto summary=format("Outfit · %s pieces",names.length);
        gtk_label_set_text(details,summary.toStringz);
        gtk_widget_set_tooltip_text(details,null);
        gtk_label_set_text(equippedNames,names.join("   /   ").toStringz);
        gtk_widget_set_tooltip_text(equippedNames,names.join("\n").toStringz);
        if(frame)
        {
            view.camera.frame(outfit.scene.bind);
            view.camera.yaw=PI/2+0.12;
        }
        outfit.scene.pose(poseTime,false);
        view.dirty=true;
        gtk_widget_queue_draw(canvas);
    }

    void leaveOutfit(bool restore)
    {
        outfit=null;
        if(timer) { g_source_remove(timer); timer=0; }
        playing=false; poseTime=0;
        gtk_button_set_label(play,"Play");
        foreach(w;[outfitBar,motion,play]) gtk_widget_set_visible(w,0);
        foreach(w;[variants,actions,adjustments]) gtk_widget_set_visible(w,1);
        updating=true;
        gtk_toggle_button_set_active(fitMode,previousFit);
        gtk_widget_set_sensitive(fitMode,1);
        updating=false;
        if(restore)
        {
            auto row=gtk_list_box_get_selected_row(list);
            if(!row && results.length)
                gtk_list_box_select_row(list,gtk_list_box_get_row_at_index(list,0));
            else select(row ? gtk_list_box_row_get_index(row) : -1);
        }
    }

    string cache(string member)
    {
        auto entry = catalog.entry(member);
        return cachedFile(toHexString(entry.hash).idup, baseName(entry.path), catalog.read(member));
    }

    string cachedArmor(ArmorPart[] parts)
    {
        import std.digest.sha : sha1Of;
        string manifest = "armor-atlas-v1";
        foreach (ref part; parts)
            manifest ~= format("|%s,%s,%s,%s:%s", part.tile.x, part.tile.y, part.tile.endX, part.tile.endY,
                toHexString(part.member.hash));
        return cachedFile(toHexString(sha1Of(manifest)).idup, "ArmorColor.tex", catalog.armorTexture(parts));
    }

    string cachedFile(string digest, string name, lazy Bytes data)
    {
        auto root = environment.get("XDG_CACHE_HOME", expandTilde("~/.cache"));
        auto folder = buildPath(root, "wswrath", "wildstar", digest);
        mkdirRecurse(folder);
        auto path = buildPath(folder, name);
        if (!path.exists)
        {
            import std.file : remove;
            auto temp = path ~ "." ~ randomUUID().toString;
            scope(exit) if (temp.exists) remove(temp);
            write(temp, data);
            rename(temp, path);
        }
        return path;
    }

    void loadVariant()
    {
        clearPreview();
        auto i = gtk_combo_box_get_active(variants);
        if (i < 0) return;
        try
        {
            auto source = models[i];
            meshPath = cache(source.path);
            sourceBytes = loadFile(meshPath);
            embeddedTextures = texturePaths(sourceBytes);
            auto count = sectionCount(sourceBytes);
            enforce(count, "This model has no mesh sections.");
            updating = true;
            gtk_combo_box_text_remove_all(section);
            gtk_combo_box_text_append_text(section, "All meshes");
            foreach (n; 0 .. count) gtk_combo_box_text_append_text(section, n.to!string.toStringz);
            gtk_combo_box_set_active(section, 0);
            updating = false;
            try
            {
                if (source.color.length) texPath = cache(source.color);
                else
                {
                    auto tiles = catalog.armorParts(source);
                    if (tiles.length) texPath = cachedArmor(tiles);
                    else foreach (path; texturePaths(sourceBytes))
                    {
                        if (!path.toLower.canFind("color") && !path.toLower.canFind("diffuse")) continue;
                        auto member = catalog.matchFile(path);
                        if (!member.length) continue;
                        texPath = cache(member);
                        break;
                    }
                }
                if (texPath.length)
                {
                    color = Diffuse(loadFile(texPath));
                    textured = true;
                }
                else textureWarning = "Color texture unavailable for " ~ source.path;
            }
            catch (Exception e) { texPath = null; textureWarning = e.msg; }
            basePath=texPath; baseColor=color;
            try
            {
                dyePath=layerPath(source,source.dyeMap);
                if (dyePath.length) dyeMask=Diffuse(loadFile(dyePath));
                normalPath=layerPath(source,source.normalMap);
                if (normalPath.length) normal=Diffuse(loadFile(normalPath));
            }
            catch(Exception e) { textureWarning=e.msg; }
            dyeChoices[]=0;
            auto preset=catalog.colorSets.get(selectedItem.colorSet ? selectedItem.colorSet : source.colorSet,[0u,0u,0u]);
            foreach (ch,id; preset) foreach (n,d;catalog.dyes)
                if (id && d.id==id) dyeChoices[ch]=cast(int)n+1;
            syncDye();
            applyDyes();
            gtk_widget_set_sensitive(section, count > 1);
            gtk_widget_set_sensitive(copyPaths, 1);
            loadSection();

        }
        catch (Exception e) { message(e.msg); }
    }

    string layerPath(SourceModel model,string map)
    {
        if (!map.length) return null;
        auto direct=catalog.matchFile(map);
        if (direct.length) return cache(direct);
        auto tiles=catalog.armorParts(model,map);
        return tiles.length ? cachedArmor(tiles) : null;
    }

    void syncDye()
    {
        auto ch=gtk_combo_box_get_active(dyeChannel);
        if (ch<0) return;
        auto idx=gtk_combo_box_get_active(variants);
        auto flags = idx>=0 && idx<models.length ? models[idx].dyeChannels : 0;
        gtk_widget_set_sensitive(dyeChoice,dyeMask.loaded && (flags & (1u<<ch)) != 0);
        updating=true; gtk_combo_box_set_active(dyeChoice,dyeChoices[ch]); updating=false;
    }

    void applyDyes()
    {
        import std.digest.sha : sha1Of;
        texPath=basePath; color=baseColor;
        if (!baseColor.loaded || !dyeMask.loaded || dyeChoices == [0,0,0]) return;
        uint[3] rows;
        foreach(i,pick;dyeChoices) if(pick>0) rows[i]=catalog.dyes[pick-1].row;
        auto key=format("dye-v2|%s|%s|%s|%s",basePath,dyePath,rows,
            toHexString(catalog.entry("Art/Dev/DyeColor_Armor_Ramp.tex").hash));
        texPath=cachedFile(toHexString(sha1Of(key)).idup,"DyedColor.tex",
            dyeTexture(baseColor,dyeMask,catalog.dyeRamp,rows));
        color=Diffuse(loadFile(texPath));
    }

    Diffuse layer(string path)
    {
        if (auto entry=path in layers) return *entry;
        return layers[path]=Diffuse(loadFile(path));
    }

    void assignMaterial(Weapon part, SourceModel source, size_t n, ref string diffusePath, ref string normalFile, ref string glowPath)
    {
        import std.digest.sha : sha1Of;
        auto mat=sectionTextures(sourceBytes,n,embeddedTextures);
        auto direct=catalog.matchFile(mat.color);
        diffusePath=texPath;
        // An explicitly bound auxiliary material has separate UVs and textures.
        bool auxiliary=direct.length && source.armorMap.length && direct!=catalog.matchFile(source.armorMap);
        if (auxiliary || (!source.color.length && !source.armorMap.length && direct.length))
            diffusePath=cache(direct);
        part.textureFile=diffusePath;
        part.textured=diffusePath.length!=0;
        if (part.textured) part.texture=diffusePath==texPath ? color : layer(diffusePath);
        if (gtk_toggle_button_get_active(normalToggle))
        {
            if (!auxiliary && normal.loaded) { part.normalMap=normal; normalFile=normalPath; }
            else
            {
                auto path=catalog.matchFile(mat.normal);
                if (path.length) { normalFile=cache(path); part.normalMap=layer(normalFile); }
            }
        }
        if (!direct.length) return;
        auto stem=stripExtension(direct).toLower;
        if (!stem.endsWith("_color")) return;
        stem=stem[0..$-6];
        string mask,gradient;
        // Only use FX maps referenced by this M3 and belonging to this section's material.
        foreach (path;embeddedTextures)
        {
            auto member=catalog.matchFile(path);
            if(member.toLower==stem~"_skinfx.tex") mask=cache(member);
            if(member.toLower==stem~"_grad_ramp.tex") gradient=cache(member);
        }
        if (!mask.length || !gradient.length) return;
        glowPath=cachedFile(toHexString(sha1Of("glow-v1|"~mask~"|"~gradient)).idup,"Glow.tex",
            glowTexture(layer(mask),layer(gradient)));
        part.emission=layer(glowPath);
    }

    void setDonor(string text, DonorMatch match=DonorMatch.init)
    {
        currentDonor=match;
        gtk_label_set_text(donorText,text.toStringz);
        gtk_widget_set_tooltip_text(donorText,text.toStringz);
        gtk_widget_set_sensitive(copyDonor,match.display!=0);
    }

    void chooseDonor(SourceModel source,Vec3[] points,bool weapon)
    {
        auto pick=gtk_combo_box_get_active(donorType);
        auto target=weapon && pick>0 ? weaponTypes[pick-1] : targetFor(source.path,selectedItem.type);
        auto suffix=raceCodes[gtk_combo_box_get_active(race)]~(gtk_combo_box_get_active(sex) ? "F" : "M");
        auto key=format("%s|%s|%s|%s",selectedItem.id,source.path,target.name,weapon ? "" : suffix);
        if(key!=donorContext) { weaponFit.clearDonor(); donorContext=key; }
        if(weapon && weaponFit.manualDonor) { setDonor("Manual · "~baseName(weaponFit.session.weapons[1].path)); return; }
        try
        {
            enforce(target.slot,"Choose the destination weapon type or open a donor manually.");
            if(!library)
            {
                enforce(!donorError.length,donorError);
                try { library=new DonorLibrary(findWrathData()); } catch(Exception e) { donorError=e.msg; throw e; }
            }
            auto chosen=library.choose(target,points,suffix,source.path.toLower.canFind("raid"));
            enforce(chosen.display,"No compatible Wrath donor for "~target.name);
            if(weapon && (!weaponFit.session.weapons[1] || weaponFit.session.weapons[1].path!=chosen.path))
                weaponFit.open(1,chosen.path);
            setDonor(chosen.label(target),chosen);
        }
        catch(Exception e) { if(weapon && weaponFit.session.weapons[1]) weaponFit.clearDonor(); setDonor(e.msg); }
    }

    void loadSection()
    {
        if (!sourceBytes.length) return;
        parts = null;
        auto selected = gtk_combo_box_get_active(section) - 1;
        size_t largest;
        if (timer) { g_source_remove(timer); timer=0; }
        bool hasGlow;
        exportGlow=exportNormal=exportPath=null;
        auto source=models[gtk_combo_box_get_active(variants)];
        Vec3[] points;
        string warning = textureWarning;
        foreach (n; 0 .. sectionCount(sourceBytes))
        {
            if (selected >= 0 && n != selected) continue;
            try
            {
                auto part = new Weapon;
                part.loadM3(sourceBytes, n, 1);
                string diffusePath=texPath, normalFile, glowPath;
                try { assignMaterial(part,source,n,diffusePath,normalFile,glowPath); }
                catch(Exception e) { warning=e.msg; }
                hasGlow |= part.emission.loaded;
                parts ~= part;
                points ~= part.positions;
                if (part.triangles.length > largest)
                {
                    largest = part.triangles.length;
                    fittingSection = cast(int)n;
                    exportPath=diffusePath; exportNormal=normalFile; exportGlow=glowPath;
                }
            }
            catch (Exception e) { warning = format("Mesh %s: %s", n, e.msg); }
        }
        bool fit=gtk_toggle_button_get_active(fitMode)!=0;
        auto path=source.path.toLower;
        auto slot=targetFor(source.path,selectedItem.type).slot;
        bool armor=path.canFind("/armor/"), weapon=path.canFind("/weapon/");
        size_t[] weaponSections;
        Vec3[] weaponPoints;
        if(weapon && parts.length)
        {
            auto primary=sectionTextures(sourceBytes,fittingSection,embeddedTextures);
            foreach(part;parts) if(sectionTextures(sourceBytes,part.section,embeddedTextures)==primary)
            {
                weaponSections~=part.section;
                weaponPoints~=part.positions;
            }
        }
        gtk_widget_set_visible(donorLine,fit && (armor || weapon));
        gtk_widget_set_visible(donorType,weapon);
        if(fit && (armor || weapon) && points.length)
        {
            chooseDonor(source,weapon ? weaponPoints : points,weapon);
        }
        bodyVisible=false; weaponVisible=false; currentFit=null; bakedSections=null;
        try
        {
            if (fit && armor && parts.length)
            {
                auto src=referenceBody(catalog,source.path);
                enforce(src.length,"Source body unavailable for this armor variant");
                if (src !in profiles) profiles[src]=sourceProfile(catalog,src);
                auto r=gtk_combo_box_get_active(race), gender=gtk_combo_box_get_active(sex);
                if (!body || body.race!=r || body.sex!=gender || bodySlot!=slot || bodyGroups!=currentDonor.groups)
                {
                    body=garmentScene(defaultLibrary(),r,gender,slot,currentDonor.groups);
                    bodySlot=slot; bodyGroups=currentDonor.groups;
                    targetProfile=characterProfile(body);
                }
                // Use the entire item's pivot even when just one material section is selected.
                Vec3 lo=[float.infinity,float.infinity,float.infinity], hi=[-float.infinity,-float.infinity,-float.infinity];
                foreach(n;0..sectionCount(sourceBytes)) foreach(v;readMesh(sourceBytes,n,1).vertices)
                    foreach(j;0..3) { lo[j]=min(lo[j],v.position[j]); hi[j]=max(hi[j],v.position[j]); }
                Vec3 middle; middle[]=(lo[]+hi[])*0.5f;
                Vec3 origin=[0,0,0];
                auto from=profiles[src], to=targetProfile;
                auto pivot=fitArmor(middle,from,to,1,0,origin,slot);
                float factor=gtk_spin_button_get_value_as_int(size)/100f;
                float offset=gtk_spin_button_get_value_as_int(lift)/100f;
                bool motionPlate=taurenHeavyPlate(source.path,r,slot);
                if(motionPlate)
                {
                    plateTarget.initialize(defaultLibrary(),r,gender,targetFor(source.path,selectedItem.type),currentDonor);
                    auto art=prepare(catalog,selectedItem,source,false,selected);
                    auto drawable=parts[0];
                    foreach(part;parts) if(part.section==fittingSection) drawable=part;
                    Mesh fitted;
                    if(slot==1)
                    {
                        fitted=art.geo;
                        plateTarget.attach(catalog,source,fitted,11,false,true);
                    }
                    else foreach(socket;[6u,5u])
                    {
                        auto pad=plateTarget.shoulderAt(catalog,source,art.geo,socket,true);
                        auto start=fitted.vertices.length;
                        enforce(start+pad.vertices.length<=ushort.max,"Fitted pauldrons exceed index range");
                        foreach(id;pad.indices) fitted.indices~=cast(ushort)(start+id);
                        fitted.vertices~=pad.vertices;
                    }
                    foreach(ref v;fitted.vertices)
                    {
                        v.position[]=pivot[]+(v.position[]-pivot[])*factor;
                        v.position[2]+=offset*to.height;
                    }
                    drawable.setMesh(fitted);
                    parts=[drawable];
                }
                else if(slot==1 || slot==3)
                {
                    auto primary=readMesh(sourceBytes,fittingSection,1);
                    RigidClearance[2] corrections;
                    foreach(side;0..(slot==1 ? 1 : 2))
                    {
                        Vec3[] fitted;
                        foreach(v;primary.vertices)
                            fitted~=fitArmor(v.position,from,to,1,0,origin,slot,side);
                        ushort[] faces;
                        for(size_t t=0;t<primary.indices.length;t+=3)
                        {
                            auto tri=primary.indices[t..t+3];
                            float y=0;
                            foreach(id;tri) y+=primary.vertices[id].position[0];
                            if(slot==1 || (y>0)==side) faces~=tri;
                        }
                        corrections[side]=chooseClearance(body.surface,to,fitted,faces,slot,side!=0);
                    }
                    currentFit = (Vec3 point) {
                        auto p=fitArmor(point,from,to,1,0,origin,slot);
                        p=corrections[slot==3 && point[0]>0].apply(p);
                        p[]=pivot[]+(p[]-pivot[])*factor;
                        p[2]+=offset*to.height;
                        return p;
                    };
                }
                else currentFit = (Vec3 point) {
                    return fitArmor(point,from,to,factor,offset,pivot,slot);
                };
                if(!motionPlate) foreach(part;parts) foreach(ref p;part.positions) p=currentFit(p);
                body.character.texture=body.baseBodyTexture;
                auto regions=garmentRegions(slot);
                if (selected<0 && regions.length && texPath.length)
                {
                    Mesh garment;
                    foreach(part;parts)
                    {
                        if (!part.textured || part.textureFile!=texPath || part.emission.loaded) continue;
                        bakedSections~=part.section;
                        auto start=garment.vertices.length;
                        enforce(start+part.positions.length<=ushort.max,"Garment exceeds bake index range");
                        foreach(i,p;part.positions)
                        {
                            Vertex v; v.position=p; v.uv=part.uv[i]; garment.vertices~=v;
                        }
                        foreach(index;part.triangles) garment.indices~=cast(ushort)(start+index);
                    }
                    if(garment.indices.length)
                        body.previewBodyBake(garment,loadFile(texPath),regions,to.height*0.065);
                }
                if(gtk_toggle_button_get_active(focus))
                {
                    points=null;
                    foreach(part;parts) points~=part.positions;
                }
                else points=body.bind;
                bodyVisible=true;
            }
            else if (fit && weapon && parts.length)
            {
                weaponFit.section=fittingSection;
                auto current=weaponFit.session.weapons[0];
                if(!current || current.path!=meshPath || current.section!=fittingSection || current.sectionIds!=weaponSections || current.textureFile!=exportPath)
                    weaponFit.open(0,meshPath,exportPath,weaponSections);
                weaponVisible=true;
            }
        }
        catch(Exception e) { warning=e.msg; }
        gtk_widget_set_visible(weaponFit.panel,weaponVisible);
        gtk_widget_set_visible(canvas,!weaponVisible);
        gtk_widget_set_sensitive(copyFitted,bodyVisible && garmentRegions(slot).length && (bakedSections.length || exportPath.length));
        gtk_widget_set_visible(bodyControls,armor && fit);
        gtk_widget_set_visible(materialControls,armor);
        gtk_widget_set_sensitive(animateToggle,hasGlow);
        view.camera.frame(points);
        if (bodyVisible) view.camera.yaw=PI/2+0.12;
        if (hasGlow && gtk_toggle_button_get_active(animateToggle) && !weaponVisible)
            timer=g_timeout_add(50,&itemsTick,null);
        message(warning.length ? warning : source.path);
        view.dirty = true;
        gtk_widget_queue_draw(canvas);
    }
}

private extern(C) void itemsClosed(Widget, void*)
{
    if (browser.timer) g_source_remove(browser.timer);
    if (browser.library) browser.library.close();
    if (browser.standalone) gtk_main_quit();
    browser = null;
}
private extern(C) void itemsFolder(Widget, void*)
{
    auto dialog = gtk_file_chooser_dialog_new("Choose WildStar Patch folder", browser.window, 2,
        "_Cancel".ptr, -6, "_Open".ptr, -3, cast(char*)null);
    scope(exit) gtk_widget_destroy(dialog);
    if (gtk_dialog_run(dialog) != -3) return;
    auto path = gtk_file_chooser_get_filename(dialog);
    if (!path) return;
    scope(exit) g_free(path);
    browser.load(path.fromStringz.idup);
}
private extern(C) void itemsCategory(Widget,void*)
{
    if (!browser || browser.updating) return;
    browser.updating=true; gtk_combo_box_set_active(browser.group,0); browser.updating=false;
    browser.search();
}
private extern(C) void itemsSearch(Widget, void*) { if (browser) browser.search(); }
private extern(C) void itemsPage(Widget, void* data)
{
    if (tag(data)) ++browser.page; else --browser.page;
    browser.fillPage();
}
private extern(C) void itemsSelected(Widget, Widget row, void*)
{
    if (browser && !browser.updating && row) browser.select(gtk_list_box_row_get_index(row));
}
private extern(C) void itemsVariant(Widget, void*) { if (browser && !browser.updating) browser.loadVariant(); }
private extern(C) void itemsSection(Widget, void*) { if (browser && !browser.updating) browser.loadSection(); }
private extern(C) void itemsCopy(Widget, void*)
{
    auto paths = browser.meshPath;
    if (browser.exportPath.length) paths ~= "\n" ~ browser.exportPath;
    if (browser.exportNormal.length) paths ~= "\n--normal=" ~ browser.exportNormal;
    if (browser.exportGlow.length) paths ~= "\n--glow=" ~ browser.exportGlow;
    gtk_clipboard_set_text(gtk_clipboard_get(gdk_atom_intern_static_string("CLIPBOARD")), paths.toStringz, -1);
    browser.message("Copied local source file paths.");
}
private extern(C) void itemsCopyFitted(Widget,void*)
{
    import std.digest.sha : sha1Of;
    import std.process : escapeShellCommand;
    auto b=browser;
    if (!b || !b.currentFit || !b.exportPath.length) return;
    try
    {
        auto fitted=fittedCopy(b.sourceBytes,b.currentFit);
        auto file=b.cachedFile(toHexString(sha1Of(fitted)).idup,baseName(b.meshPath),fitted);
        auto stem=modelStem(b.body.race,b.body.sex);
        auto inputs=escapeShellCommand([file,b.bakedSections.length ? b.texPath : b.exportPath,asset(b.body.library,stem~".m2"),
            asset(b.body.library,stem~"00.skin")]);
        import std.algorithm : map;
        auto meshes=b.bakedSections.length ? b.bakedSections : [cast(size_t)b.fittingSection];
        auto args=format("%s --prefit --opaque --meshes=%s --sections=%s --reach=%.7g --sex=%s",inputs,
            meshes.map!(i=>i.to!string).join(","), b.body.bodySections.map!(i=>i.to!string).join(","),
            b.targetProfile.height*0.065,b.body.sex ? "F" : "M");
        if (b.exportNormal.length) args ~= " " ~ escapeShellCommand(["--normal="~b.exportNormal]);
        gtk_clipboard_set_text(gtk_clipboard_get(gdk_atom_intern_static_string("CLIPBOARD")),args.toStringz,-1);
        b.message("Copied fitted M3, texture, WoW character, skin and bake options.");
    }
    catch(Exception e) { b.message(e.msg); }
}
private extern(C) void itemsRefit(Widget,void*) { if(browser && !browser.updating) browser.loadSection(); }
private extern(C) void itemsSet(Widget,void*)
{
    auto b=browser;
    if (!b || !b.selectedItem.sets.length) return;
    string wanted;
    foreach(name;b.selectedItem.sets) if(b.catalog.sets.canFind(name)) { wanted=name; break; }
    if(!wanted.length) return;
    b.updating=true;
    gtk_entry_set_text(b.query,"");
    gtk_combo_box_set_active(b.category,0);
    gtk_combo_box_set_active(b.group,0);
    b.updating=false;
    b.search();
    foreach(i,name;b.visibleSets) if (name==wanted) { gtk_combo_box_set_active(b.group,cast(int)i+1); break; }
}
private extern(C) void itemsChannel(Widget,void*) { if(browser && !browser.updating) browser.syncDye(); }
private extern(C) void itemsDye(Widget,void*)
{
    if(!browser || browser.updating || !browser.dyeMask.loaded) return;
    auto ch=gtk_combo_box_get_active(browser.dyeChannel), pick=gtk_combo_box_get_active(browser.dyeChoice);
    if(ch<0 || pick<0) return;
    browser.dyeChoices[ch]=pick;
    try { browser.applyDyes(); browser.loadSection(); }
    catch(Exception e) { browser.message(e.msg); }
}
private extern(C) int itemsTick(void*)
{
    if (!browser) return 0;
    if(browser.outfit && browser.playing)
    {
        auto scene=browser.outfit.scene;
        browser.poseTime=cast(uint)(((g_get_monotonic_time()-browser.motionStarted)/1000)%scene.motion.duration);
        scene.pose(browser.poseTime,false);
    }
    browser.view.dirty=true; gtk_widget_queue_draw(browser.canvas); return 1;
}
private extern(C) int itemsDraw(Widget w, Cairo cr, void*)
{
    auto b = browser;
    auto width = gtk_widget_get_allocated_width(w), height = gtk_widget_get_allocated_height(w);
    if (b.view.dirty || b.view.width != width || b.view.height != height)
    {
        b.view.begin(width, height);
        if(b.outfit)
            b.outfit.scene.renderParts((part,tint)=>b.view.drawModel(part,tint,b.poseTime/1000.0));
        else if (b.bodyVisible) b.view.drawModel(b.body.character,0x8797a4);
        double time=b.timer ? g_get_monotonic_time()/1_000_000.0 : 0;
        foreach (part; b.parts)
        {
            if(b.bodyVisible && b.bakedSections.canFind(part.section) && !gtk_toggle_button_get_active(b.shell)) continue;
            b.view.drawModel(part, 0x78c2d1,time);
        }
    }
    auto image = cairo_image_surface_create_for_data(cast(ubyte*)b.view.pixels.ptr, 0,
        b.view.width, b.view.height, 4*b.view.width);
    cairo_set_source_surface(cr, image, 0, 0);
    cairo_paint(cr);
    cairo_surface_destroy(image);
    return 1;
}
private extern(C) int itemsPress(Widget, void* event, void*)
{
    browser.dragging = true;
    gdk_event_get_coords(event, &browser.mouseX, &browser.mouseY);
    return 1;
}
private extern(C) int itemsRelease(Widget, void*, void*) { browser.dragging = false; return 1; }
private extern(C) int itemsMove(Widget w, void* event, void*)
{
    auto b = browser;
    if (!b.dragging) return 0;
    double x,y;
    gdk_event_get_coords(event, &x, &y);
    b.view.camera.yaw += (x-b.mouseX)*0.012;
    b.view.camera.pitch = clamp(b.view.camera.pitch+(y-b.mouseY)*0.012, -PI/2, PI/2);
    b.mouseX = x; b.mouseY = y;
    b.view.dirty = true;
    gtk_widget_queue_draw(w);
    return 1;
}
private extern(C) int itemsScroll(Widget w, void* event, void*)
{
    int direction;
    double dx = 0, dy = 0;
    if (!gdk_event_get_scroll_direction(event, &direction)) return 0;
    if (direction == 0) dy = -1;
    else if (direction == 1) dy = 1;
    else if (!gdk_event_get_scroll_deltas(event, &dx, &dy)) return 0;
    browser.view.camera.zoom = clamp(browser.view.camera.zoom * exp(-dy*0.16), 0.1, 24.0);
    browser.view.dirty = true;
    gtk_widget_queue_draw(w);
    return 1;
}

private extern(C) void itemsShell(Widget,void*) { browser.view.dirty=true; gtk_widget_queue_draw(browser.canvas); }

private extern(C) void itemsDonor(Widget,void*)
{
    auto d=browser.currentDonor;
    auto text=format("Wrath item %s · display %s\n%s\n%s",d.item,d.display,d.path,d.second).strip;
    gtk_clipboard_set_text(gtk_clipboard_get(gdk_atom_intern_static_string("CLIPBOARD")),text.toStringz,-1);
}

private extern(C) void donorFolder(Widget,void*)
{
    auto dialog=gtk_file_chooser_dialog_new("Choose Wrath Data folder",browser.window,2,"_Cancel".ptr,-6,"_Open".ptr,-3,cast(char*)null);
    scope(exit) gtk_widget_destroy(dialog);
    if(gtk_dialog_run(dialog)!=-3) return;
    auto file=gtk_file_chooser_get_filename(dialog); if(!file) return;
    scope(exit) g_free(file);
    try
    {
        auto path=file.fromStringz.idup;
        auto lib=new DonorLibrary(path);
        if(browser.library) browser.library.close();
        browser.library=lib; browser.donorError=null; browser.donorContext=null;
        mkdirRecurse(cacheRoot); write(buildPath(cacheRoot,"client-path"),path);
        if(browser.outfit)
        {
            browser.outfit.changeCharacter(gtk_combo_box_get_active(browser.race),gtk_combo_box_get_active(browser.sex),lib,true);
            browser.refreshOutfit(false);
        }
        else browser.loadSection();
    } catch(Exception e) { browser.message(e.msg); }
}

private extern(C) void itemsPort(Widget,void*)
{
    import std.process : escapeShellCommand;
    import std.path : dirName;
    auto b=browser;
    int g=gtk_combo_box_get_active(b.group);
    string[] args=[thisExePath(),"port","--patch="~dirName(b.catalog.archive),
        "--variant="~raceCodes[gtk_combo_box_get_active(b.race)]~(gtk_combo_box_get_active(b.sex) ? "F" : "M")];
    string label, suffix;
    if (b.outfit)
    {
        foreach (item; b.outfit.worn) if (item.id) args~="--item="~item.idText;
        label="equipped outfit";
        suffix="outfit";
    }
    else
    {
        args~=g>0 ? "--set="~b.visibleSets[g-1] : "--item="~b.selectedItem.idText;
        label=g>0 ? b.visibleSets[g-1] : b.selectedItem.name;
        suffix=b.selectedItem.idText;
    }
    auto pick=gtk_combo_box_get_active(b.donorType);
    if(!b.outfit && b.weaponVisible && !g && pick>0) args~="--type="~weaponTypes[pick-1].name;
    if(!b.outfit && !g && b.weaponVisible)
    {
        auto fit=b.weaponFit.session;
        if(fit.weapons[0].sectionIds.length>1)
        {
            import std.algorithm : map;
            args~="--meshes="~fit.weapons[0].sectionIds.map!(i=>i.to!string).join(",");
        }
        else args~="--mesh="~fit.weapons[0].section.to!string;
        args~="--source-model="~b.models[gtk_combo_box_get_active(b.variants)].path;
        if(fit.weapons[1] && (b.weaponFit.manualDonor || fit.complete))
            args~="--donor-m2="~fit.weapons[1].path;
        if(fit.complete && fit.valid) args~=fit.anchorArgument();
        else { if(fit.flipTip) args~="--flip-tip"; if(fit.flipFace) args~="--flip-face"; }
    }
    args~="--out=wrath-port-"~suffix;
    auto command=escapeShellCommand(args);
    gtk_clipboard_set_text(gtk_clipboard_get(gdk_atom_intern_static_string("CLIPBOARD")),command.toStringz,-1);
    b.message("Copied batch port command for "~label~".");
}

private extern(C) void itemsCharacter(Widget,void*)
{
    auto b=browser;
    if(!b || b.updating) return;
    if(b.outfit)
    {
        try
        {
            b.outfit.changeCharacter(gtk_combo_box_get_active(b.race),gtk_combo_box_get_active(b.sex),b.outfitDonors());
            b.refreshOutfit(true);
        }
        catch(Exception e)
        {
            b.updating=true;
            gtk_combo_box_set_active(b.race,cast(int)b.outfit.scene.race);
            gtk_combo_box_set_active(b.sex,cast(int)b.outfit.scene.sex);
            b.updating=false; b.message(e.msg);
        }
        return;
    }
    if(!b.models.length) return;
    auto next=cast(int)preferredVariant(b.models,races[gtk_combo_box_get_active(b.race)],gtk_combo_box_get_active(b.sex)!=0);
    if(gtk_combo_box_get_active(b.variants)!=next) gtk_combo_box_set_active(b.variants,next);
    else b.loadSection();
}

private extern(C) void itemsEquipSet(Widget,void*)
{
    try { browser.wearSet(); } catch(Exception e) { browser.message(e.msg); }
}

private extern(C) void itemsActivate(Widget,Widget row,void*)
{
    auto b=browser;
    if(!b || !b.outfit || b.updating || !row) return;
    auto item=b.catalog.items[b.results[b.page*pageSize+gtk_list_box_row_get_index(row)]];
    try
    {
        b.outfit.equipPiece(item,gtk_combo_box_get_active(b.race),gtk_combo_box_get_active(b.sex),b.outfitDonors());
        b.refreshOutfit(false);
        b.message("Equipped "~item.name~". Click another armor piece to swap its slot.");
    }
    catch(Exception e) { b.message(e.msg); }
}

private extern(C) void itemsLeaveOutfit(Widget,void*) { browser.leaveOutfit(true); }

private extern(C) void itemsMotion(Widget,void*)
{
    auto b=browser;
    if(!b || b.updating || !b.outfit) return;
    try
    {
        b.outfit.scene.selectMotion(gtk_combo_box_get_active(b.motion));
        b.poseTime=0; b.motionStarted=g_get_monotonic_time();
        b.refreshOutfit(false);
    }
    catch(Exception e)
    {
        b.updating=true; gtk_combo_box_set_active(b.motion,cast(int)b.outfit.scene.animation); b.updating=false;
        b.message(e.msg);
    }
}

private extern(C) void itemsPlay(Widget,void*)
{
    auto b=browser;
    if(!b || !b.outfit) return;
    b.playing=!b.playing;
    if(b.playing)
    {
        b.motionStarted=g_get_monotonic_time()-cast(long)b.poseTime*1000;
        b.timer=g_timeout_add(40,&itemsTick,null);
    }
    else if(b.timer) { g_source_remove(b.timer); b.timer=0; }
    gtk_button_set_label(b.play,b.playing ? "Pause" : "Play");
}
