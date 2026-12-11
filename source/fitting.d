module fitting;

import binaryio;
import mesh : Mesh, Vec3;
import std.algorithm : max, min, swap;
import std.exception : enforce;
import std.math : abs, atan2, cos, isFinite, sin, sqrt;

Bytes skinArray(Bytes skin, uint offset, uint stride)
{
    enforce(span(skin, 0, 4) == cast(Bytes)"SKIN", "Expected a Wrath SKIN file");
    return span(skin, number!uint(skin, offset + 4), ulong(number!uint(skin, offset)) * stride);
}

Vec3[] referencePositions(Bytes file)
{
    enforce(file.length >= 304 && file[0 .. 4] == cast(Bytes)"MD20" &&
            number!uint(file, 4) == 264, "Expected a Wrath v264 reference M2");
    auto count = number!uint(file, 0x3c);
    auto offset = number!uint(file, 0x40);
    enforce(count > 0 && offset >= 304, "Invalid reference vertex array");
    auto vertices = span(file, offset, ulong(count) * 48);
    auto positions = new Vec3[count];
    foreach (i, ref p; positions)
        foreach (j, ref coord; p)
        {
            coord = number!float(vertices, i * 48 + j * 4);
            enforce(coord.isFinite, "Nonfinite reference vertex");
        }
    return positions;
}

Vec3[] meshPositions(const Mesh mesh)
{
    auto positions = new Vec3[mesh.vertices.length];
    foreach (i, ref p; positions) p = mesh.vertices[i].position;
    return positions;
}

private alias V = double[3];
private double dot(V a, V b) { return a[0]*b[0] + a[1]*b[1] + a[2]*b[2]; }
private V cross(V a, V b)
{
    return [a[1]*b[2]-a[2]*b[1], a[2]*b[0]-a[0]*b[2], a[0]*b[1]-a[1]*b[0]];
}

private struct Frame
{
    V origin;
    V[3] axes = [[1,0,0], [0,1,0], [0,0,1]];
    double size;
}

private Frame frame(const(Vec3)[] points, const(size_t)[] ids)
{
    Frame f;
    if (!ids.length)
    {
        Vec3 low = points[0], high = low;
        foreach (p; points)
            foreach (j, coord; p)
            {
                low[j] = min(low[j], coord);
                high[j] = max(high[j], coord);
            }
        f.size = 0;
        foreach (j; 0 .. 3)
        {
            f.origin[j] = (double(low[j]) + high[j]) / 2;
            f.size = max(f.size, double(high[j]) - low[j]);
        }
        enforce(f.size > 0, "Cannot fit a mesh with zero extent");
        return f;
    }

    foreach (id; ids) enforce(id < points.length, "Landmark vertex index out of range");
    V side, top;
    foreach (j; 0 .. 3)
    {
        f.origin[j] = points[ids[0]][j];
        side[j] = points[ids[1]][j] - f.origin[j];
        top[j] = points[ids[2]][j] - f.origin[j];
    }
    f.size = sqrt(dot(side, side));
    enforce(f.size > 0, "First two landmarks coincide");
    f.axes[0][] = side[] / f.size;
    auto normal = cross(f.axes[0], top);
    auto height = sqrt(dot(normal, normal));
    enforce(height > 1e-6 * sqrt(dot(top, top)), "Choose three noncollinear landmarks");
    f.axes[2][] = normal[] / height;
    f.axes[1] = cross(f.axes[2], f.axes[0]);
    return f;
}

// Principal axes are measured in the original bind space. Both weapon formats
// commonly place the grip near their local origin, including when their long
// axes and the planes of their blades are different.
private Frame weaponFrame(const(Vec3)[] points)
{
    enforce(points.length,"Empty weapon mesh");
    V mean=[0,0,0];
    foreach(p;points) foreach(i;0..3) mean[i]+=p[i];
    mean[]/=cast(double)points.length;
    V[3] covariance=[[0,0,0],[0,0,0],[0,0,0]];
    foreach(p;points) foreach(i;0..3) foreach(j;0..3)
        covariance[i][j]+=(p[i]-mean[i])*(p[j]-mean[j]);
    V[3] eigen=[[1,0,0],[0,1,0],[0,0,1]];
    // Jacobi diagonalization of the symmetric 3x3 covariance matrix.
    foreach(sweep;0..12) foreach(i;0..2) foreach(j;i+1..3)
    {
        auto off=covariance[i][j];
        if(abs(off)<1e-14*(1+abs(covariance[i][i])+abs(covariance[j][j]))) continue;
        auto angle=0.5*atan2(2*off,covariance[i][i]-covariance[j][j]);
        auto c=cos(angle), s=sin(angle);
        foreach(k;0..3)
        {
            auto a=covariance[k][i], b=covariance[k][j];
            covariance[k][i]=c*a+s*b; covariance[k][j]=c*b-s*a;
            a=eigen[i][k]; b=eigen[j][k];
            eigen[i][k]=c*a+s*b; eigen[j][k]=c*b-s*a;
        }
        foreach(k;0..3)
        {
            auto a=covariance[i][k], b=covariance[j][k];
            covariance[i][k]=c*a+s*b; covariance[j][k]=c*b-s*a;
        }
    }
    int[3] order=[0,1,2];
    foreach(i;0..2) foreach(j;i+1..3)
        if(covariance[order[j]][order[j]]>covariance[order[i]][order[i]]) swap(order[i],order[j]);
    Frame f;
    foreach(i;0..2)
    {
        auto axis=eigen[order[i]];
        size_t major;
        foreach(j;1..3) if(abs(axis[j])>abs(axis[major])) major=j;
        if(axis[major]<0) axis[] *= -1;
        if(axis[major]>0.98) { axis[]=0; axis[major]=1; }
        if(i)
        {
            auto projection=dot(axis,f.axes[0]);
            axis[]-=projection*f.axes[0][];
            axis[]/=sqrt(dot(axis,axis));
        }
        f.axes[i]=axis;
    }
    auto longAxis=f.axes[0];
    double low=double.infinity,high=-double.infinity;
    foreach(p;points)
    {
        auto along=dot(longAxis,[double(p[0]),double(p[1]),double(p[2])]);
        low=min(low,along); high=max(high,along);
    }
    f.size=high-low;
    enforce(f.size>0 && f.size.isFinite,"Cannot orient a weapon with zero extent");
    if(-low>high+0.02*f.size) f.axes[0][] *= -1;
    f.axes[2]=cross(f.axes[0],f.axes[1]);
    f.origin[] = 0;
    foreach(axis;f.axes)
    {
        low=double.infinity; high=-double.infinity;
        foreach(p;points)
        {
            auto along=dot(axis,[double(p[0]),double(p[1]),double(p[2])]);
            low=min(low,along); high=max(high,along);
        }
        f.origin[]+=axis[]*((low+high)*0.5);
    }
    return f;
}

// A similarity transform between two bind-pose frames. Positions use translation
// and uniform scale. Unit normals only rotate.
struct RigidFit
{
    private Frame src, dst;
    double scale;

    this(const(Vec3)[] from, const(size_t)[] fromIds,
         const(Vec3)[] to, const(size_t)[] toIds)
    {
        enforce(from.length && to.length, "Both meshes need vertices");
        enforce(fromIds.length == toIds.length && (!fromIds.length || fromIds.length == 3),
                "Expected three source and three reference indices");
        src = frame(from, fromIds);
        dst = frame(to, toIds);
        scale = dst.size / src.size;
    }

    private V rotate(V value) const
    {
        V rotated = [0,0,0];
        foreach (j; 0 .. 3)
            rotated[] += dst.axes[j][] * dot(value, src.axes[j]);
        return rotated;
    }

    Vec3 position(Vec3 value) const
    {
        V delta;
        foreach (j; 0 .. 3) delta[j] = value[j] - src.origin[j];
        auto mapped = rotate(delta);
        Vec3 result;
        foreach (j; 0 .. 3)
        {
            result[j] = cast(float)(dst.origin[j] + mapped[j]*scale);
            enforce(result[j].isFinite, "Fit exceeds float32 position range");
        }
        return result;
    }

    Vec3 normal(Vec3 value) const
    {
        auto n = rotate([double(value[0]), double(value[1]), double(value[2])]);
        return [cast(float)n[0], cast(float)n[1], cast(float)n[2]];
    }
}

RigidFit weaponAlignment(const(Vec3)[] source,const(Vec3)[] donor,const(size_t)[] ids=null,
                         bool flipTip=false,bool flipFace=false)
{
    enforce(!ids.length || ids.length==6,"Expected six weapon landmarks");
    if(ids.length) return RigidFit(source,ids[0..3],donor,ids[3..6]);
    RigidFit fit;
    fit.src=weaponFrame(source);
    fit.dst=weaponFrame(donor);
    if(flipTip) { fit.dst.axes[0][] *= -1; fit.dst.axes[2][] *= -1; }
    if(flipFace) { fit.dst.axes[1][] *= -1; fit.dst.axes[2][] *= -1; }
    fit.scale=fit.dst.size/fit.src.size;
    return fit;
}

void applyFit(ref Mesh mesh,RigidFit fit)
{
    foreach(ref v;mesh.vertices)
    {
        v.position=fit.position(v.position);
        v.normal=fit.normal(v.normal);
    }
}

// Transform in attachment-local space. The first landmark is the pivot, the
// second fixes scale and direction, and the third fixes roll around that line.
double fitRigid(ref Mesh mesh, const(Vec3)[] donor, const(size_t)[] ids, bool mirrorY)
{
    enforce(mesh.vertices.length && donor.length, "Both meshes need vertices");
    enforce(!ids.length || ids.length == 6, "Expected three source and three reference indices");
    if (mirrorY)
    {
        foreach (ref v; mesh.vertices)
        {
            v.position[1] = -v.position[1];
            v.normal[1] = -v.normal[1];
        }
        for (size_t i = 0; i < mesh.indices.length; i += 3)
            swap(mesh.indices[i+1], mesh.indices[i+2]);
    }
    auto fit = RigidFit(meshPositions(mesh), ids[0 .. $/2], donor, ids[$/2 .. $]);
    applyFit(mesh,fit);
    return fit.scale;
}
