module baking;

import armor : Region;
import binaryio;
import diffuse;
import fitting;
import mesh;
import std.algorithm : min, max, sort, clamp;
import std.exception : enforce;
import std.math : floor, ceil, isFinite;

private alias V = double[3];
private alias UV = double[2];
private V minus(V a, V b) { V r; r[] = a[] - b[]; return r; }
private double dot(V a, V b) { return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]; }
private double area(UV a, UV b, UV c)
{
    return (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]);
}

private struct Hit
{
    double distance2;
    UV uv;
    const(Face)* face;
}

private struct Face
{
    V[3] p; // fitted source triangle in character bind space
    UV[3] uv;
    V center;

    void nearest(V query, ref Hit hit) const
    {
        auto a = minus(p[1], p[0]), b = minus(p[2], p[0]), c = minus(query, p[0]);
        auto aa = dot(a, a), bb = dot(b, b), ab = dot(a, b), ac = dot(a, c), bc = dot(b, c);
        auto det = aa * bb - ab * ab;
        double[3] weights;
        // Project onto the triangle plane. An exterior point is closest to one of the edges.
        if (det > 1e-14 * aa * bb)
        {
            weights[1] = (bb * ac - ab * bc) / det;
            weights[2] = (aa * bc - ab * ac) / det;
            weights[0] = 1 - weights[1] - weights[2];
            if (min(weights[0], weights[1], weights[2]) >= 0)
            {
                V residual;
                residual[] = c[] - a[] * weights[1] - b[] * weights[2];
                record(weights, dot(residual, residual), hit);
                return;
            }
        }
        foreach (i; 0 .. 3)
        {
            auto j = (i + 1) % 3;
            auto edge = minus(p[j], p[i]), delta = minus(query, p[i]);
            auto length2 = dot(edge, edge);
            auto t = length2 ? clamp(dot(delta, edge) / length2, 0.0, 1.0) : 0;
            delta[] -= edge[] * t;
            weights[] = 0;
            weights[i] = 1 - t;
            weights[j] = t;
            record(weights, dot(delta, delta), hit);
        }
    }

    private void record(double[3] w, double d2, ref Hit hit) const
    {
        if (d2 >= hit.distance2) return;
        hit.distance2 = d2;
        hit.face = &this;
        foreach (j; 0 .. 2) hit.uv[j] = w[0] * uv[0][j] + w[1] * uv[1][j] + w[2] * uv[2][j];
    }
}

// Median-split spatial index over source faces, reused across all output texels.
private class Branch
{
    V low, high;
    Branch left, right;
    Face[] leaf;

    this(Face[] faces)
    {
        low = high = faces[0].p[0];
        foreach (ref f; faces) foreach (p; f.p) foreach (j; 0 .. 3)
        {
            low[j] = min(low[j], p[j]);
            high[j] = max(high[j], p[j]);
        }
        if (faces.length <= 8)
        {
            leaf = faces;
            return;
        }
        int axis = 0;
        foreach (j; 1 .. 3)
            if (high[j] - low[j] > high[axis] - low[axis]) axis = j;
        faces.sort!((ref a, ref b) => a.center[axis] < b.center[axis]);
        left = new Branch(faces[0 .. $/2]);
        right = new Branch(faces[$/2 .. $]);
    }

    double lowerBound(V p) const
    {
        double d2 = 0;
        foreach (j; 0 .. 3)
        {
            auto d = max(low[j] - p[j], p[j] - high[j], 0.0);
            d2 += d * d;
        }
        return d2;
    }

    void nearest(V p, ref Hit hit) const
    {
        if (leaf.length)
        {
            foreach (ref face; leaf) face.nearest(p, hit);
            return;
        }
        auto dLeft = left.lowerBound(p), dRight = right.lowerBound(p);
        auto first = dLeft <= dRight ? left : right;
        auto second = dLeft <= dRight ? right : left;
        if (min(dLeft, dRight) < hit.distance2) first.nearest(p, hit);
        if (max(dLeft, dRight) < hit.distance2) second.nearest(p, hit);
    }
}

void listSections(Bytes skin)
{
    import std.stdio : writefln;
    auto rows = skinArray(skin, 28, 48);
    foreach (i; 0 .. rows.length / 48)
        writefln("section %s  geoset %s  triangles %s", i, number!ushort(rows, i * 48),
                 number!ushort(rows, i * 48 + 10) / 3);
}

private Face[] targetFaces(Bytes model, Bytes skin, const(Vec3)[] donor, size_t[] sections)
{
    auto remap = skinArray(skin, 4, 2), indices = skinArray(skin, 12, 2), rows = skinArray(skin, 28, 48);
    auto verts = number!uint(model, 0x40);
    Face[] result;
    foreach (section; sections)
    {
        enforce(section < rows.length / 48, "SKIN section index out of range");
        auto row = rows[section * 48 .. $];
        uint first = number!ushort(row, 8) + (uint(number!ushort(row, 2)) << 16);
        uint count = number!ushort(row, 10);
        enforce(count % 3 == 0, "Invalid triangle count");
        auto tris = span(indices, ulong(first) * 2, ulong(count) * 2);
        for (size_t t = 0; t < tris.length; t += 6)
        {
            Face target;
            foreach (j; 0 .. 3)
            {
                auto id = number!ushort(remap, 2u * number!ushort(tris, t + 2 * j));
                enforce(id < donor.length, "Invalid character vertex reference");
                foreach (k; 0 .. 3) target.p[j][k] = donor[id][k];
                foreach (k; 0 .. 2)
                {
                    auto coord = number!float(model, verts + 48UL * id + 32 + 4 * k);
                    enforce(coord.isFinite, "Nonfinite character UV");
                    target.uv[j][k] = double(coord) * 256;
                }
            }
            result ~= target;
        }
    }
    return result;
}

// Clip the selected character triangles to the requested atlas rectangles.
// Interpolate XYZ along clipped edges so a large body geoset can serve as a donor.
private Vec3[] regionBounds(const(Face)[] targets, const(Region)[] regions)
{
    struct Corner { UV uv; V position; }
    Vec3 low = float.infinity, high = -float.infinity;
    foreach (ref face; targets) foreach (ref r; regions)
    {
        Corner[8] polygon, clipped;
        size_t count = 3;
        foreach (j; 0 .. 3) polygon[j] = Corner(face.uv[j], face.p[j]);
        foreach (edge; 0 .. 4)
        {
            if (!count) break;
            auto axis = edge / 2;
            auto upper = (edge % 2) != 0;
            double bound = axis ? r.y : r.x;
            if (upper) bound += axis ? r.h : r.w;
            size_t next = 0;
            auto prev = polygon[count-1];
            foreach (cur; polygon[0 .. count])
            {
                double d0 = prev.uv[axis]-bound, d1 = cur.uv[axis]-bound;
                if ((d0 < 0 && d1 > 0) || (d0 > 0 && d1 < 0))
                {
                    auto t = d0 / (d0-d1);
                    clipped[next].uv[] = prev.uv[] + (cur.uv[]-prev.uv[])*t;
                    clipped[next].position[] = prev.position[] + (cur.position[]-prev.position[])*t;
                    ++next;
                }
                if (upper ? d1 <= 0 : d1 >= 0) clipped[next++] = cur;
                prev = cur;
            }
            polygon = clipped;
            count = next;
        }
        double twiceArea = 0;
        foreach (j; 2 .. count) twiceArea += area(polygon[0].uv, polygon[j-1].uv, polygon[j].uv);
        if (!twiceArea) continue;
        foreach (corner; polygon[0 .. count]) foreach (j; 0 .. 3)
        {
            low[j] = min(low[j], cast(float)corner.position[j]);
            high[j] = max(high[j], cast(float)corner.position[j]);
        }
    }
    enforce(low[0].isFinite, "Selected sections do not cover the fitting regions");
    return [low, high];
}

ubyte[] bakeRegion(ref Mesh source, Bytes tex, Bytes model, Bytes skin, Region region,
                   size_t[] anchors, size_t[] sections, const(Region)[] fitRegions, double reach, bool fitted = false, bool opaque = false, bool allowEmpty = false, int texelScale = 1)
{
    enforce(sections.length, "Choose target SKIN section indices with --sections");
    enforce(reach.isFinite && reach > 0 && (reach * reach).isFinite, "Projection reach must be finite and positive");
    auto donor = referencePositions(model);
    auto targets = targetFaces(model, skin, donor, sections);
    if (!fitted)
    {
        auto reference = anchors.length ? donor : regionBounds(targets, fitRegions);
        fitRigid(source, reference, anchors, false);
    }
    auto faces = new Face[source.indices.length / 3];
    foreach (i, ref f; faces)
    {
        foreach (j; 0 .. 3)
        {
            auto v = source.vertices[source.indices[3 * i + j]];
            foreach (axis; 0 .. 3) f.p[j][axis] = v.position[axis];
            foreach (axis; 0 .. 2) f.uv[j][axis] = v.uv[axis];
        }
        f.center[] = (f.p[0][] + f.p[1][] + f.p[2][]) / 3;
    }
    auto tree = new Branch(faces);
    auto image = Diffuse(tex);
    enforce(texelScale==1 || texelScale==2 || texelScale==4,"Unsupported atlas resolution");
    int w=region.w,h=region.h;
    struct Transfer { const(Face)* face; V point,dx,dy; }
    Transfer[] transfer;
    if(texelScale>1) transfer.length=w*h;
    auto pixels = new ubyte[4 * w * h]; // transparent outside the projected garment
    auto best = new double[w * h];
    best[] = reach * reach;
    size_t hits = 0;
    foreach (ref target; targets)
    {
        auto uv = target.uv;
        auto pos = target.p;
        foreach (ref p; uv)
        {
            p[0]-=region.x; p[1]-=region.y;
        }
        // Rasterize the character triangle in this atlas region and interpolate
        // its bind-pose XYZ before querying the fitted source surface.
        auto det = area(uv[0], uv[1], uv[2]);
        if (det == 0) continue;
        int[2] lo, hi;
        foreach (k; 0 .. 2)
        {
            auto limit = k ? h : w;
            lo[k] = cast(int)clamp(floor(min(uv[0][k], uv[1][k], uv[2][k])), 0.0, double(limit));
            hi[k] = cast(int)clamp(ceil(max(uv[0][k], uv[1][k], uv[2][k])), 0.0, double(limit));
        }
        V dx,dy;
        if(transfer.length)
        {
            // Derivatives of bind-space position with respect to Wrath atlas UV.
            dx[]=((pos[1][]-pos[0][])*(uv[2][1]-uv[0][1])-
                  (pos[2][]-pos[0][])*(uv[1][1]-uv[0][1]))/det;
            dy[]=((pos[2][]-pos[0][])*(uv[1][0]-uv[0][0])-
                  (pos[1][]-pos[0][])*(uv[2][0]-uv[0][0]))/det;
        }
        foreach (y; lo[1] .. hi[1]) foreach (x; lo[0] .. hi[0])
        {
            UV sample=[x + 0.5, y + 0.5];
            auto a = area(uv[1], uv[2], sample) / det, b = area(uv[2], uv[0], sample) / det, c = 1 - a - b;
            if (min(a, b, c) < -1e-10) continue;
            V q;
            q[] = pos[0][] * a + pos[1][] * b + pos[2][] * c;
            auto i = y * w + x;
            Hit hit;
            hit.distance2 = best[i];
            tree.nearest(q,hit);
            if (hit.distance2 >= best[i]) continue;
            best[i] = hit.distance2;
            if(transfer.length) { transfer[i]=Transfer(hit.face,q,dx,dy); ++hits; continue; }
            pixels[4 * i .. 4 * i + 4] = image.sample(hit.uv[0], hit.uv[1])[];
            if (opaque) pixels[4*i+3]=255;
            ++hits;
        }
    }
    enforce(allowEmpty || hits > 0, "No texels reached the source mesh; check region, sections, landmarks and reach");
    if(transfer.length)
    {
        int width=w*texelScale, height=h*texelScale;
        auto detail=new ubyte[4*width*height];
        foreach(i,ref mapping;transfer) if(mapping.face)
        {
            // Keep the native visibility decision. Project the four corners
            // onto its source face so UV interpolation never spans an atlas seam.
            UV[4] corners;
            foreach(j;0..4)
            {
                V q;
                q[]=mapping.point[]+mapping.dx[]*((j%2)-0.5)+mapping.dy[]*((j/2)-0.5);
                Hit corner; corner.distance2=double.infinity;
                mapping.face.nearest(q,corner);
                corners[j]=corner.uv;
            }
            foreach(y;0..texelScale) foreach(x;0..texelScale)
            {
                double u=(x+0.5)/texelScale,v=(y+0.5)/texelScale;
                UV sample;
                sample[]=corners[0][]*((1-u)*(1-v))+corners[1][]*(u*(1-v))+
                         corners[2][]*((1-u)*v)+corners[3][]*(u*v);
                auto at=4*((i/w*texelScale+y)*width+i%w*texelScale+x);
                detail[at..at+4]=image.sample(sample[0],sample[1])[];
                if(opaque) detail[at+3]=255;
            }
        }
        return rawBLP(width,height,detail);
    }
    return rawBLP(w, h, pixels);
}
