module animation;

import binaryio, fitting, mesh;
import std.algorithm : clamp, min;
import std.exception : enforce;
import std.math : isFinite, sqrt, abs, acos, sin;

enum motionNames = ["Idle", "Walk", "Run", "Attack (one hand)", "Attack (two hands)"];
enum motionIds = [0, 4, 5, 17, 18];

Bytes m2Array(Bytes data, size_t desc, uint stride)
{
    return span(data, number!uint(data,desc+4), ulong(number!uint(data,desc))*stride);
}

Vec3 readPoint(Bytes data, size_t pos)
{
    Vec3 p;
    foreach (i, ref x; p)
    {
        x = number!float(data,pos+4*i);
        enforce(x.isFinite, "Nonfinite M2 coordinate");
    }
    return p;
}

struct Affine
{
    float[4][3] m = [[1,0,0,0],[0,1,0,0],[0,0,1,0]];

    Vec3 point(Vec3 p) const
    {
        Vec3 q;
        foreach (i, ref v; q) v=m[i][3]+m[i][0]*p[0]+m[i][1]*p[1]+m[i][2]*p[2];
        return q;
    }

    Affine inverse() const
    {
        Affine a;
        foreach(i;0..3) foreach(j;0..3)
        {
            auto r=(j+1)%3, s=(j+2)%3, u=(i+1)%3, v=(i+2)%3;
            a.m[i][j]=m[r][u]*m[s][v]-m[r][v]*m[s][u];
        }
        float det=m[0][0]*a.m[0][0]+m[0][1]*a.m[1][0]+m[0][2]*a.m[2][0];
        enforce(det.isFinite && abs(det)>1e-8f,"Degenerate attachment transform");
        foreach(i;0..3)
        {
            a.m[i][0..3] /= det;
            a.m[i][3]=-(a.m[i][0]*m[0][3]+a.m[i][1]*m[1][3]+a.m[i][2]*m[2][3]);
        }
        return a;
    }

    Affine compose(ref const Affine child) const
    {
        Affine a;
        foreach (i; 0..3) foreach (j; 0..4)
        {
            a.m[i][j]=m[i][0]*child.m[0][j]+m[i][1]*child.m[1][j]+m[i][2]*child.m[2][j];
            if (j==3) a.m[i][j]+=m[i][3];
        }
        return a;
    }
}

private alias Value = float[4];
private struct Track
{
    uint[] times;
    Value[] values;
    bool linear, rotation;
    uint period;

    this(Bytes model, Bytes keys, size_t header, size_t sequence, bool quaternion)
    {
        rotation=quaternion;
        auto global=number!short(model,header+2);
        if (global >= 0)
        {
            auto periods=m2Array(model,0x14,4);
            period=number!uint(periods,4*global);
            sequence=0;
            keys=model;
        }
        auto t=m2Array(model,header+4,8);
        auto v=m2Array(model,header+12,8);
        if (!t.length && !v.length) return;
        enforce(t.length==v.length,"Mismatched animation track arrays");
        if (sequence >= t.length/8) return;
        auto timeData=span(keys,number!uint(t,sequence*8+4),ulong(number!uint(t,sequence*8))*4);
        auto stride=quaternion ? 8u : 12u;
        auto valueData=span(keys,number!uint(v,sequence*8+4),ulong(number!uint(v,sequence*8))*stride);
        enforce(timeData.length/4==valueData.length/stride,"Mismatched animation keys");
        if (!timeData.length) return;
        auto interpolation=number!ushort(model,header);
        enforce(interpolation<=1,"Unsupported spline bone track");
        linear=interpolation==1;
        times.length=values.length=timeData.length/4;
        foreach (i,ref value; values)
        {
            times[i]=number!uint(timeData,4*i);
            enforce(!i || times[i]>=times[i-1],"Unsorted animation keys");
            if (quaternion)
            {
                foreach (j,ref component; value)
                {
                    int s=number!short(valueData,i*stride+2*j);
                    component=(s<0 ? s+32768 : s-32767)/32767f;
                }
                normalize(value);
            }
            else
            {
                auto xyz=readPoint(valueData,i*stride);
                value[0..3]=xyz[];
                value[3]=0;
            }
        }
    }

    Value sample(uint time, uint globalTime, Value fallback) const
    {
        if (!times.length) return fallback;
        if (period) time=globalTime%period;
        if (time<=times[0]) return values[0];
        if (time>=times[$-1]) return values[$-1];
        size_t lo=0, hi=times.length-1;
        while (hi-lo>1)
        {
            auto mid=(lo+hi)/2;
            if (times[mid]<=time) lo=mid; else hi=mid;
        }
        if (!linear) return values[lo];
        float f=float(time-times[lo])/(times[hi]-times[lo]);
        float a=1-f,b=f;
        if (rotation)
        {
            float dot=0;
            foreach (j; 0..4) dot+=values[lo][j]*values[hi][j];
            float cosine=clamp(abs(dot),0f,1f);
            if (cosine<0.9995f)
            {
                auto angle=acos(cosine);
                a=sin((1-f)*angle)/sin(angle);
                b=sin(f*angle)/sin(angle);
            }
            if (dot<0) b=-b;
        }
        Value result;
        result[]=values[lo][]*a+values[hi][]*b;
        if (rotation) normalize(result);
        return result;
    }
}

private void normalize(ref Value q)
{
    float len=0;
    foreach (x; q) len+=x*x;
    if (len>0) q[]/=sqrt(len);
    else q=[0,0,0,1];
}

private struct Bone
{
    short parent;
    Vec3 pivot;
    Track translation, rotation, scaling;

    Affine matrix(uint time,uint globalTime) const
    {
        auto t=translation.sample(time,globalTime,[0,0,0,0]);
        auto q=rotation.sample(time,globalTime,[0,0,0,1]);
        auto s=scaling.sample(time,globalTime,[1,1,1,0]);
        float x=q[0],y=q[1],z=q[2],w=q[3];
        Affine a;
        a.m=[[1-2*(y*y+z*z),2*(x*y-z*w),2*(x*z+y*w),0],
             [2*(x*y+z*w),1-2*(x*x+z*z),2*(y*z-x*w),0],
             [2*(x*z-y*w),2*(y*z+x*w),1-2*(x*x+y*y),0]];
        foreach (i; 0..3)
        {
            foreach (j; 0..3) a.m[i][j]*=s[j];
            a.m[i][3]=pivot[i]+t[i]-a.m[i][0]*pivot[0]-a.m[i][1]*pivot[1]-a.m[i][2]*pivot[2];
        }
        return a;
    }
}

class Motion
{
    uint duration;
    private Bone[] bones;
    Affine[] pose;

    this(Bytes model, uint id, Bytes delegate(ushort,ushort) external)
    {
        auto sequences=m2Array(model,0x1c,64);
        size_t i;
        for (; i<sequences.length/64; ++i)
            if (number!ushort(sequences,i*64)==id && number!ushort(sequences,i*64+2)==0) break;
        enforce(i<sequences.length/64,"Character is missing the selected motion");
        auto seq=sequences[i*64..$];
        size_t aliases;
        while (number!uint(seq,12)&0x40)
        {
            i=number!ushort(seq,62);
            enforce(++aliases<=sequences.length/64 && i<sequences.length/64,"Invalid M2 sequence alias");
            seq=sequences[i*64..$];
        }
        duration=number!uint(seq,4);
        enforce(duration>0,"Empty character motion");
        auto keys=(number!uint(seq,12)&0x130) ? model :
            external(number!ushort(seq,0),number!ushort(seq,2));
        auto rows=m2Array(model,0x2c,88);
        bones.length=pose.length=rows.length/88;
        foreach (j,ref bone; bones)
        {
            auto row=rows[j*88..$];
            bone.parent=number!short(row,8);
            enforce(bone.parent>=-1 && bone.parent<cast(long)j,"Unordered or invalid character bone hierarchy");
            bone.pivot=readPoint(row,76);
            auto offset=number!uint(model,0x30)+j*88;
            bone.translation=Track(model,keys,offset+16,i,false);
            bone.rotation=Track(model,keys,offset+36,i,true);
            bone.scaling=Track(model,keys,offset+56,i,false);
        }
    }

    void evaluate(uint ms)
    {
        foreach (i,ref bone; bones)
        {
            auto local=bone.matrix(ms%duration,ms);
            pose[i]=bone.parent<0 ? local : pose[bone.parent].compose(local);
        }
    }
}

struct Influence { ubyte[4] weights, bones; }

Influence[] influences(Bytes model, size_t boneCount)
{
    auto vertices=m2Array(model,0x3c,48);
    auto result=new Influence[vertices.length/48];
    foreach (i,ref influence; result)
    {
        auto at=i*48+12;
        influence.weights[]=vertices[at..at+4];
        influence.bones[]=vertices[at+4..at+8];
        foreach (j,w; influence.weights)
            enforce(!w || influence.bones[j]<boneCount,"Invalid character vertex bone");
    }
    return result;
}

void skinVertices(const(Vec3)[] bind, const(Influence)[] skin, const(Affine)[] bones, Vec3[] output)
{
    foreach (i,ref p; output)
    {
        p[]=0;
        uint total;
        foreach (j,w; skin[i].weights) if (w)
        {
            auto transformed=bones[skin[i].bones[j]].point(bind[i]);
            p[]+=transformed[]*float(w);
            total+=w;
        }
        if (total) p[]/=float(total); else p=bind[i];
    }
}
