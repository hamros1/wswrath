module itembrowser;

import binaryio, diffuse, itemcatalog, mesh, nativegui, scene, viewport, viewcontrols;
import std.algorithm : canFind, clamp, endsWith, min;
import std.conv : to;
import std.digest : toHexString;
import std.exception : enforce;
import std.file : exists, mkdirRecurse, rename, thisExePath, write;
import std.format : format;
import std.math : PI, exp;
import std.path : baseName, buildPath, expandTilde;
import std.process : environment;
import std.string : fromStringz, toLower, toStringz, strip;
import std.uuid : randomUUID;

private Browser browser;
private enum pageSize = 60;

void showItemBrowser(bool standalone = false, string patch = null)
{
    if (browser) { gtk_window_present(browser.window); return; }
    browser = new Browser(standalone);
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
    Widget canvas, status, openFit, copyPaths;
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
        add(header, button("Choose Patch folder…", cast(Callback)&itemsFolder));
        auto filters = box(0, 8);
        add(root, filters);
        query = gtk_search_entry_new();
        gtk_entry_set_placeholder_text(query, "Search by item name, type, appearance or item ID");
        on(query, "search-changed", cast(Callback)&itemsSearch);
        add(filters, query, true);
        filter = gtk_check_button_new_with_label("With 3D models");
        gtk_toggle_button_set_active(filter, 1);
        on(filter, "toggled", cast(Callback)&itemsSearch);
        add(filters, filter);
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
        auto actions = box(0, 6);
        add(right, actions);
        add(actions, label("Mesh"));
        section = gtk_combo_box_text_new();
        on(section, "changed", cast(Callback)&itemsSection);
        add(actions, section);
        copyPaths = button("Copy source paths", cast(Callback)&itemsCopy);
        openFit = button("Open in fitting viewer", cast(Callback)&itemsFit);
        add(actions, copyPaths);
        add(actions, openFit);
        add(right, label("Drag to orbit   ·   Scroll to zoom"));
        status = label("Choose the WildStar Patch folder containing ClientData.index and ClientData.archive.");
        gtk_label_set_ellipsize(status, 3);
        add(root, status);
        clearPreview();
        gtk_widget_set_sensitive(previous, 0);
        gtk_widget_set_sensitive(next, 0);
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
            catalog = loaded;
            search();
        }
        catch (Exception e) { message(e.msg); }
    }

    void search()
    {
        if (!catalog) return;
        results = catalog.search(gtk_entry_get_text(query).fromStringz.idup.strip,
                                 gtk_toggle_button_get_active(filter) != 0);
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
            auto text = label(item.name);
            gtk_label_set_ellipsize(text, 3);
            gtk_widget_set_tooltip_text(text, format("%s · %s · #%s", item.name, item.type, item.id).toStringz);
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
            auto first = gtk_list_box_get_row_at_index(list, 0);
            updating = true;
            gtk_list_box_select_row(list, first);
            updating = false;
            select(0);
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
        gtk_widget_set_sensitive(openFit, 0);
        gtk_widget_set_sensitive(copyPaths, 0);
        gtk_widget_set_sensitive(section, 0);
        gtk_widget_queue_draw(canvas);
    }

    void select(int row)
    {
        clearPreview();
        updating = true;
        gtk_combo_box_text_remove_all(variants);
        models = null;
        gtk_label_set_text(details, "Select an item");
        if (row >= 0)
        {
            auto item = catalog.items[results[page*pageSize + row]];
            auto title = format("%s   ·   #%s   %s", item.name, item.id, item.type);
            gtk_label_set_text(details, title.toStringz);
            gtk_widget_set_tooltip_text(details, title.toStringz);
            if (auto look = item.display in catalog.appearances) models = look.models;
            foreach (m; models) gtk_combo_box_text_append_text(variants, baseName(m.path).toStringz);
        }
        gtk_widget_set_sensitive(variants, models.length > 1);
        gtk_combo_box_set_active(variants, models.length ? 0 : -1);
        updating = false;
        if (models.length) loadVariant();
        else message("This item has no resolved standalone 3D model.");
    }

    string cache(string member)
    {
        auto entry = catalog.entry(member);
        auto root = environment.get("XDG_CACHE_HOME", expandTilde("~/.cache"));
        auto folder = buildPath(root, "wswrath", "wildstar", toHexString(entry.hash).idup);
        mkdirRecurse(folder);
        auto path = buildPath(folder, baseName(entry.path));
        if (!path.exists)
        {
            import std.file : remove;
            auto data = catalog.read(member);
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
            auto count = sectionCount(sourceBytes);
            enforce(count, "This model has no mesh sections.");
            updating = true;
            gtk_combo_box_text_remove_all(section);
            gtk_combo_box_text_append_text(section, "All meshes");
            foreach (n; 0 .. count) gtk_combo_box_text_append_text(section, n.to!string.toStringz);
            gtk_combo_box_set_active(section, 0);
            updating = false;
            if (!source.color.length)
                foreach (ref path; texturePaths(sourceBytes))
                    if (path.toLower.canFind("color") || path.toLower.canFind("diffuse"))
                    {
                        source.color = catalog.matchFile(path);
                        if (source.color.length) break;
                    }
            if (source.color.length)
                try
                {
                    texPath = cache(source.color);
                    color = Diffuse(loadFile(texPath));
                    textured = true;
                }
                catch (Exception e) { textureWarning = e.msg; }
            gtk_widget_set_sensitive(section, count > 1);
            gtk_widget_set_sensitive(copyPaths, 1);
            loadSection();

        }
        catch (Exception e) { message(e.msg); }
    }

    void loadSection()
    {
        if (!sourceBytes.length) return;
        parts = null;
        auto selected = gtk_combo_box_get_active(section) - 1;
        size_t largest;
        Vec3[] points;
        string warning = textureWarning;
        foreach (n; 0 .. sectionCount(sourceBytes))
        {
            if (selected >= 0 && n != selected) continue;
            try
            {
                auto part = new Weapon;
                part.loadM3(sourceBytes, n, 1);
                part.textured = textured;
                part.texture = color;
                parts ~= part;
                points ~= part.positions;
                if (part.triangles.length > largest)
                {
                    largest = part.triangles.length;
                    fittingSection = cast(int)n;
                }
            }
            catch (Exception e) { warning = format("Mesh %s: %s", n, e.msg); }
        }
        view.camera.frame(points);
        gtk_widget_set_sensitive(openFit, parts.length > 0);
        gtk_widget_set_tooltip_text(openFit, format("Open mesh %s for landmark fitting", fittingSection).toStringz);
        message(warning.length ? warning : models[gtk_combo_box_get_active(variants)].path);
        view.dirty = true;
        gtk_widget_queue_draw(canvas);
    }
}

private extern(C) void itemsClosed(Widget, void*)
{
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
    if (browser.texPath.length) paths ~= "\n" ~ browser.texPath;
    gtk_clipboard_set_text(gtk_clipboard_get(gdk_atom_intern_static_string("CLIPBOARD")), paths.toStringz, -1);
    browser.message("Copied local source file paths.");
}
private extern(C) void itemsFit(Widget, void*)
{
    try
    {
        auto b = browser;
        const(char*)[] args = [thisExePath().toStringz, b.meshPath.toStringz,
            ("--mesh=" ~ b.fittingSection.to!string).toStringz];
        if (b.textured) args ~= ("--texture=" ~ b.texPath).toStringz;
        args ~= null;
        enforce(g_spawn_async(null, args.ptr, null, 0, null, null, null, null), "Could not open the fitting viewer");
    }
    catch (Exception e) { browser.message(e.msg); }
}
private extern(C) int itemsDraw(Widget w, Cairo cr, void*)
{
    auto b = browser;
    auto width = gtk_widget_get_allocated_width(w), height = gtk_widget_get_allocated_height(w);
    if (b.view.dirty || b.view.width != width || b.view.height != height)
    {
        b.view.begin(width, height);
        foreach (part; b.parts) b.view.drawModel(part, 0x78c2d1);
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
