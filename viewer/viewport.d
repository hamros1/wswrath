module viewport;

import mesh : Vec3;
import scene;
import std.algorithm : clamp, min, max;
import std.math : cos, sin, sqrt, abs, floor, ceil, PI;

struct Point { double x, y, z; }

struct Camera
{
    double yaw = 0.18, pitch = 0.16, zoom = 1, panX = 0, panY = 0;
    double[3] center = [0,0,0];
    double extent = 1;

    void frame(const(Vec3)[] points)
    {
        this = Camera.init;
        if (!points.length) return;
        Vec3 low = points[0], high = low;
        foreach (p; points) foreach (j; 0 .. 3)
        {
            low[j] = min(low[j],p[j]);
            high[j] = max(high[j],p[j]);
        }
        extent = 0;
        foreach (j; 0 .. 3)
        {
            center[j] = (double(high[j])+low[j])/2;
            extent = max(extent,double(high[j])-low[j]);
        }
        if (!extent) extent = 1;
        // A blade running along Y is edge-on in the default XZ view.
        if (double(high[1])-low[1] > double(high[0])-low[0]) yaw += PI/2;
    }
}

struct Projection
{
    Camera camera;
    double scale, cy, sy, cp, sp, ox, oy;

    this(Camera cam, int width, int height)
    {
        camera = cam;
        scale = min(width,height)*0.82*cam.zoom/cam.extent;
        cy = cos(cam.yaw); sy = sin(cam.yaw);
        cp = cos(cam.pitch); sp = sin(cam.pitch);
        ox = width*0.5+cam.panX; oy = height*0.5+cam.panY;
    }

    Point project(Vec3 p) const
    {
        double x = p[0]-camera.center[0], y = p[1]-camera.center[1], z = p[2]-camera.center[2];
        auto forward = y*cy-x*sy;
        return Point(ox+(x*cy+y*sy)*scale, oy-(z*cp-forward*sp)*scale, (-forward*cp-z*sp)*scale);
    }
}

private double edge(Point a, Point b, double x, double y)
{
    return (b.x-a.x)*(y-a.y) - (b.y-a.y)*(x-a.x);
}

// The depth and face buffers serve both drawing and front-surface picking.
class Viewport
{
    Camera camera;
    Projection projection;
    Point[] points;
    uint[] pixels;
    private double[] depth;
    private int[] faceAt;
    int width, height;
    bool dirty = true;

    void render(Weapon model, int w, int h, bool donor)
    {
        if (!dirty && w == width && h == height) return;
        begin(w,h);
        if (!model) { points = null; return; }
        drawModel(model,donor ? 0xc2b28d : 0x78c2d1);
    }

    void begin(int w, int h)
    {
        dirty = false;
        width = w; height = h;
        projection = Projection(camera,w,h);
        auto count = size_t(w)*h;
        pixels.length = depth.length = faceAt.length = count;
        pixels[] = 0xff172332;
        depth[] = -double.infinity;
        faceAt[] = -1;
        // A faint screen grid provides a scale reference while orbiting.
        foreach (y; 0 .. h)
            for (int x = (w/2)%32; x < w; x += 32)
                pixels[size_t(y)*w+x] = 0xff1e2b3a;
        for (int y = (h/2)%32; y < h; y += 32) pixels[y*w .. (y+1)*w] = 0xff1e2b3a;
    }

    void drawModel(Weapon model, uint tint)
    {
        int w = width, h = height;
        points.length = model.positions.length;
        foreach (i, p; model.positions) points[i] = projection.project(p);
        for (size_t t = 0; t < model.triangles.length; t += 3)
        {
            auto ids = model.triangles[t .. t+3];
            auto a = points[ids[0]], b = points[ids[1]], c = points[ids[2]];
            auto det = edge(a,b,c.x,c.y);
            if (abs(det)<1e-8) continue;
            int x0 = cast(int)clamp(floor(min(a.x,b.x,c.x)),0.0,double(w));
            int x1 = cast(int)clamp(ceil(max(a.x,b.x,c.x)),0.0,double(w));
            int y0 = cast(int)clamp(floor(min(a.y,b.y,c.y)),0.0,double(h));
            int y1 = cast(int)clamp(ceil(max(a.y,b.y,c.y)),0.0,double(h));
            auto nx = (b.y-a.y)*(c.z-a.z)-(b.z-a.z)*(c.y-a.y);
            auto ny = (b.z-a.z)*(c.x-a.x)-(b.x-a.x)*(c.z-a.z);
            auto length = sqrt(nx*nx+ny*ny+det*det);
            auto light = 0.44 + 0.56*abs((-0.32*nx-0.42*ny+0.846*det)/length);
            foreach (y; y0 .. y1) foreach (x; x0 .. x1)
            {
                auto i = size_t(y)*w+x;
                double u = edge(b,c,x+0.5,y+0.5)/det;
                double v = edge(c,a,x+0.5,y+0.5)/det;
                double s = 1-u-v;
                if (min(u,v,s)<0) continue;
                auto z = a.z*u+b.z*v+c.z*s;
                if (z <= depth[i]) continue;
                uint r = tint>>16, g = (tint>>8)&255, blue = tint&255;
                if (model.textured)
                {
                    auto uv0 = model.uv[ids[0]], uv1 = model.uv[ids[1]], uv2 = model.uv[ids[2]];
                    auto texel = model.texture.sample(uv0[0]*u+uv1[0]*v+uv2[0]*s,
                                                      uv0[1]*u+uv1[1]*v+uv2[1]*s);
                    r = texel[2]; g = texel[1]; blue = texel[0];
                }
                pixels[i] = 0xff000000 | (cast(uint)(r*light)<<16) |
                            (cast(uint)(g*light)<<8) | cast(uint)(blue*light);
                depth[i] = z;
                faceAt[i] = cast(int)t;
            }
        }
    }

    int pick(Weapon model, double x, double y) const
    {
        if (!model || x<0 || y<0 || x>=width || y>=height) return -1;
        auto t = faceAt[cast(size_t)y*width+cast(size_t)x];
        if (t<0) return -1;
        double best = double.infinity;
        int closest = -1;
        foreach (id; model.triangles[t .. t+3])
        {
            auto p = points[id];
            auto d = (p.x-x)*(p.x-x)+(p.y-y)*(p.y-y);
            if (d<best) { best=d; closest=id; }
        }
        return closest;
    }
}
