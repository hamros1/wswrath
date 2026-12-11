// Fit a socket-local mesh against the volume swept by an animated character.
module motionfit;

import mesh : Mesh, Vec3, Vertex, rebuildNormals;
import std.exception : enforce;
import std.algorithm : clamp, min, max;
import std.math : abs, ceil, floor, round, sqrt, cos, sin, PI;
import armorscene, animation, binaryio;
import std.algorithm : canFind;
import std.string : toLower;

class MotionEnvelope
{
    private Vec3 origin;
    private float cell;
    private int[3] dim;
    private int[3] stride;
    private ubyte[] occupied;
    private int[] nearest;

    this(const(Vec3)[] points)
    {
        Vec3 lo=float.infinity, hi=-float.infinity;
        foreach(p;points) foreach(j;0..3) { lo[j]=min(lo[j],p[j]); hi[j]=max(hi[j],p[j]); }
        Vec3 span; span[]=hi[]-lo[];
        cell=max(span[0],span[1],span[2],0.1f)/64;
        foreach(j;0..3)
        {
            origin[j]=lo[j]-cell*20;
            dim[j]=cast(int)ceil(span[j]/cell)+41;
        }
        stride=[1,dim[0],dim[0]*dim[1]];
        occupied=new ubyte[dim[2]*stride[2]];
    }

    // Scan-convert signed triangle crossings. A majority of three views tolerates
    // open necklines and duplicate seams in the visible character geosets.
    void includePose(const(Vec3)[] body,const(ushort)[] indices,ubyte[] frequency=null)
    {
        auto vertices=new Vec3[body.length];
        foreach(i,p;body) vertices[i][]=(p[]-origin[])/cell;
        auto votes=new ubyte[occupied.length];
        auto shell=new ubyte[occupied.length];
        auto crossings=new short[occupied.length];
        foreach(axis;0..3)
        {
            crossings[]=0;
            auto u=(axis+1)%3, v=(axis+2)%3;
            for(size_t t=0;t<indices.length;t+=3)
            {
                auto a=vertices[indices[t]], b=vertices[indices[t+1]], c=vertices[indices[t+2]];
                auto det=(b[u]-a[u])*(c[v]-a[v])-(b[v]-a[v])*(c[u]-a[u]);
                if(abs(det)<1e-6f) continue;
                int u0=max(0,cast(int)ceil(min(a[u],b[u],c[u]))), u1=min(dim[u]-1,cast(int)floor(max(a[u],b[u],c[u])));
                int v0=max(0,cast(int)ceil(min(a[v],b[v],c[v]))), v1=min(dim[v]-1,cast(int)floor(max(a[v],b[v],c[v])));
                for(int y=v0;y<=v1;++y) for(int x=u0;x<=u1;++x)
                {
                    float f=((x-a[u])*(c[v]-a[v])-(y-a[v])*(c[u]-a[u]))/det;
                    float g=((b[u]-a[u])*(y-a[v])-(b[v]-a[v])*(x-a[u]))/det;
                    if(f<0 || g<0 || f+g>1) continue;
                    auto z=a[axis]+f*(b[axis]-a[axis])+g*(c[axis]-a[axis]);
                    auto surface=cast(int)round(z);
                    if(surface>=0 && surface<dim[axis]) shell[x*stride[u]+y*stride[v]+surface*stride[axis]]=1;
                    auto hit=max(0,cast(int)ceil(z));
                    if(hit<dim[axis]) crossings[x*stride[u]+y*stride[v]+hit*stride[axis]]+= det>0 ? 1 : -1;
                }
            }
            foreach(y;0..dim[v]) foreach(x;0..dim[u])
            {
                int winding;
                int index=x*stride[u]+y*stride[v];
                foreach(i;0..dim[axis])
                {
                    winding+=crossings[index];
                    if(winding) ++votes[index];
                    index+=stride[axis];
                }
            }
        }
        foreach(i,v;votes) if(v>=2 || shell[i])
        {
            if(frequency.length) ++frequency[i];
            else occupied[i]=1;
        }
    }

    private float distance2(int index,int x,int y,int z) const
    {
        if(index<0) return float.infinity;
        int dx=index%dim[0]-x, dy=index/dim[0]%dim[1]-y, dz=index/stride[2]-z;
        return dx*dx+dy*dy+dz*dz;
    }

    private ubyte[] expanded(ubyte[] solid,int passes)
    {
        foreach(pass;0..passes)
        {
            auto next=solid.dup;
            foreach(z;1..dim[2]-1) foreach(y;1..dim[1]-1) foreach(x;1..dim[0]-1)
            {
                int i=x+y*stride[1]+z*stride[2];
                foreach(s;stride) if(solid[i+s] || solid[i-s]) next[i]=1;
            }
            solid=next;
        }
        return solid;
    }

    void includeStrikeContact(ubyte[] frequency,int samples)
    {
        // Reserve room for sustained contact near the shoulder or muzzle.
        // A hand crossing the visor for one frame must not cut a hand-sized hole.
        auto nearby=expanded(occupied,3);
        foreach(i,count;frequency)
            if(nearby[i] && count*3>=samples) occupied[i]=1;
    }

    void finish()
    {
        occupied=expanded(occupied,2);
        nearest.length=occupied.length;
        foreach(i,solid;occupied) nearest[i]=solid ? -1 : cast(int)i;
        // Propagate the nearest free cell, measuring Euclidean distance to the
        // seed rather than adding path lengths through the grid.
        foreach(pass;0..4)
        {
            bool reverse=(pass%2)!=0;
            int[] neighbors;
            foreach(dz;-1..2) foreach(dy;-1..2) foreach(dx;-1..2)
            {
                auto off=dx+dy*stride[1]+dz*stride[2];
                if(reverse ? off>0 : off<0) neighbors~=off;
            }
            foreach(zz;1..dim[2]-1) foreach(yy;1..dim[1]-1) foreach(xx;1..dim[0]-1)
            {
                int x=reverse ? dim[0]-1-xx : xx, y=reverse ? dim[1]-1-yy : yy, z=reverse ? dim[2]-1-zz : zz;
                int i=x+y*stride[1]+z*stride[2];
                if(!occupied[i]) continue;
                float best=distance2(nearest[i],x,y,z);
                foreach(off;neighbors)
                {
                    auto seed=nearest[i+off];
                    auto d=distance2(seed,x,y,z);
                    if(d<best) { best=d; nearest[i]=seed; }
                }
            }
        }
    }

    private float[] signedDistance;
    void measureDistance()
    {
        signedDistance.length=occupied.length;
        foreach(i,solid;occupied) signedDistance[i]=solid ? -100f : 100f;
        foreach(pass;0..2) foreach(ii;0..occupied.length)
        {
            auto i=pass ? occupied.length-1-ii : ii;
            float d=abs(signedDistance[i]);
            foreach(axis;0..3)
            {
                auto k=i/stride[axis]%dim[axis];
                if(pass ? k+1>=dim[axis] : !k) continue;
                auto j=pass ? i+stride[axis] : i-stride[axis];
                d=min(d,occupied[j]==occupied[i] ? abs(signedDistance[j])+1 : 0.5f);
            }
            signedDistance[i]=occupied[i] ? -d : d;
        }
    }

    private float clearance(Vec3 p) const
    {
        int base;
        Vec3 frac;
        foreach(j;0..3)
        {
            auto pos=(p[j]-origin[j])/cell;
            int k=clamp(cast(int)floor(pos),0,dim[j]-2);
            frac[j]=clamp(pos-k,0f,1f);
            base+=k*stride[j];
        }
        float d=0;
        foreach(z;0..2) foreach(y;0..2) foreach(x;0..2)
            d+=signedDistance[base+x+y*stride[1]+z*stride[2]]*
                (x?frac[0]:1-frac[0])*(y?frac[1]:1-frac[1])*(z?frac[2]:1-frac[2]);
        return d;
    }

    void trim(ref Mesh mesh)
    {
        if(!signedDistance.length) measureDistance();
        Mesh output;
        ushort[Vertex] ids;
        Vertex between(Vertex a,Vertex b,float t)
        {
            Vertex v;
            v.position[]=a.position[]+(b.position[]-a.position[])*t;
            v.normal[]=a.normal[]+(b.normal[]-a.normal[])*t;
            auto length=sqrt(v.normal[0]^^2+v.normal[1]^^2+v.normal[2]^^2);
            if(length>0) v.normal[]/=length;
            v.uv[]=a.uv[]+(b.uv[]-a.uv[])*t;
            return v;
        }
        void emit(Vertex a,Vertex b,Vertex c)
        {
            foreach(v;[a,b,c])
            {
                if(v !in ids)
                {
                    enforce(output.vertices.length<ushort.max,"Motion fit exceeds M2 vertex limit");
                    ids[v]=cast(ushort)output.vertices.length;
                    output.vertices~=v;
                }
                output.indices~=ids[v];
            }
        }
        void face(Vertex[3] v,float[3] d,int level)
        {
            float span=0;
            foreach(j;0..3)
            {
                float distance=0;
                foreach(k;0..3) distance+=abs(v[j].position[k]-v[(j+1)%3].position[k]);
                span=max(span,distance/cell);
            }
            if(min(d[0],d[1],d[2])>span) { emit(v[0],v[1],v[2]); return; }
            if(max(d[0],d[1],d[2]) < -span) return;
            if(span>2 && level<6)
            {
                Vertex[3] mid; float[3] dm;
                foreach(j;0..3)
                {
                    mid[j]=between(v[j],v[(j+1)%3],0.5f);
                    dm[j]=clearance(mid[j].position);
                }
                Vec3 middle; middle[]=(v[0].position[]+v[1].position[]+v[2].position[])/3;
                if(min(d[0],d[1],d[2],dm[0],dm[1],dm[2],clearance(middle))>1)
                { emit(v[0],v[1],v[2]); return; }
                foreach(j;0..3) face([v[j],mid[j],mid[(j+2)%3]],[d[j],dm[j],dm[(j+2)%3]],level+1);
                face(mid,dm,level+1);
                return;
            }
            Vertex[4] poly; size_t n;
            foreach(j;0..3)
            {
                auto k=(j+1)%3;
                if(d[j]>0) poly[n++]=v[j];
                if((d[j]>0)!=(d[k]>0)) poly[n++]=between(v[j],v[k],d[j]/(d[j]-d[k]));
            }
            if(n>=3) emit(poly[0],poly[1],poly[2]);
            if(n==4) emit(poly[0],poly[2],poly[3]);
        }
        for(size_t t=0;t<mesh.indices.length;t+=3)
        {
            Vertex[3] v; float[3] d;
            foreach(j;0..3) { v[j]=mesh.vertices[mesh.indices[t+j]]; d[j]=clearance(v[j].position); }
            face(v,d,0);
        }
        enforce(output.indices.length<=ushort.max,"Motion fit exceeds M2 section index limit");
        mesh=output;
    }

    Vec3 push(Vec3 p) const
    {
        int i=0;
        foreach(j;0..3)
        {
            auto n=cast(int)round((p[j]-origin[j])/cell);
            if(n<0 || n>=dim[j]) return [0,0,0];
            i+=n*stride[j];
        }
        auto dest=nearest[i];
        if(dest<0 || dest==i) return [0,0,0];
        Vec3 delta=[dest%dim[0],dest/dim[0]%dim[1],dest/stride[2]];
        foreach(j;0..3) delta[j]=origin[j]+cell*delta[j]-p[j];
        return delta;
    }

    Vec3 outward(Vec3 p, Vec3 center, bool helmet, bool left) const
    {
        Vec3 shift=push(p);
        if(shift==[0f,0f,0f]) return shift;
        Vec3 dir;
        if(helmet)
        {
            dir[] = p[]-center[];
            // The back rim sits against the hump. Raise it clear of the hump
            // while giving the muzzle room in front and the cheeks room sideways.
            dir[2]=max(dir[2], -dir[0]+0.035f);
            dir[0]=max(dir[0],0.035f);
        }
        else dir=[0f,left ? 0.75f : -0.75f,1f];
        auto length=sqrt(dir[0]^^2+dir[1]^^2+dir[2]^^2);
        dir[]/=length;
        auto maxStep=cast(int)ceil((sqrt(shift[0]^^2+shift[1]^^2+shift[2]^^2)*1.6f+cell)/cell);
        for(int step=1;step<=maxStep;step++)
        {
            Vec3 q; q[]=p[]+dir[]*(step*cell);
            if(push(q)==[0f,0f,0f]) { q[]-=p[]; return q; }
        }
        return shift;
    }

    void conform(ref Mesh mesh, Vec3 center, bool helmet, bool left)
    {
        // Weld positions for the solver only. UV seams retain independent vertices.
        int[Vec3] ids;
        int[] remap;
        Vec3[] p;
        foreach(v;mesh.vertices)
        {
            auto id=v.position in ids;
            if(!id) { ids[v.position]=cast(int)p.length; p~=v.position; }
            remap~=ids[v.position];
        }
        auto original=p.dup;
        auto sums=new Vec3[p.length];
        auto counts=new float[p.length];
        foreach(pass;0..24)
        {
            foreach(ref v;sums) v[]=0;
            counts[]=0;
            foreach(i,v;p)
            {
                auto correction=outward(v,center,helmet,left);
                if(correction!=[0f,0f,0f]) { sums[i][]=correction[]; counts[i]=1; }
            }
            for(size_t f=0;f<mesh.indices.length;f+=3)
            {
                int[3] tri;
                foreach(j;0..3) tri[j]=remap[mesh.indices[f+j]];
                Vec3 middle; middle[]=(p[tri[0]][]+p[tri[1]][]+p[tri[2]][])/3;
                auto correction=outward(middle,center,helmet,left);
                foreach(j,id;tri)
                {
                    auto other=tri[(j+1)%3];
                    Vec3 edge; edge[]=(p[id][]+p[other][])*0.5f;
                    auto shift=outward(edge,center,helmet,left);
                    if(shift!=[0f,0f,0f])
                    {
                        sums[id][]+=shift[]; sums[other][]+=shift[];
                        ++counts[id]; ++counts[other];
                    }
                    if(correction!=[0f,0f,0f]) { sums[id][]+=correction[]; ++counts[id]; }
                    // Spread displacement across adjacent faces to preserve small details.
                    sums[id][]+=(p[other][]-original[other][]-p[id][]+original[id][])*0.18f;
                    counts[id]+=0.18f;
                }
            }
            foreach(i,ref v;p) if(counts[i]>0)
            {
                v[]+=sums[i][]/counts[i]*0.85f;
                Vec3 delta; delta[]=v[]-original[i][];
                auto len=sqrt(delta[0]^^2+delta[1]^^2+delta[2]^^2);
                if(len>5*cell) v[]=original[i][]+delta[]*(5*cell/len);
            }
        }
        foreach(i,ref v;mesh.vertices) v.position=p[remap[i]];
    }
}


bool taurenHeavyPlate(string path,size_t race,uint slot)
{
    return races[race]=="Tauren" && (slot==1 || slot==3) &&
        path.toLower.canFind("/armor/heavy/heavy_005/");
}

// The muzzle, mane and shoulder sockets occupy different space as the neck and
// arms move. Study them in the moving item's coordinates to produce a static M2.
class TaurenPlateFit
{
    MotionEnvelope field;
    Vec3 center;
    bool helmet, left, female;

    this(ArmorScene scene,uint socketId)
    {
        helmet=socketId==11; left=socketId==6; female=scene.sex!=0;
        center=helmet ? [female ? -0.06f : 0.02f,0f,-0.18f] : [0f,0f,0f];
        Vec3[] bounds=helmet ? [[-0.60f,-0.30f,-0.61f],[0.42f,0.30f,0.41f]] :
                               [[-0.23f,-0.22f,-0.11f],[0.23f,0.22f,0.21f]];
        field=new MotionEnvelope(bounds);
        auto row=attachmentRecord(scene.model,socketId);
        auto socket=readPoint(row,8), bone=number!ushort(row,4);
        auto weights=influences(scene.model,number!uint(scene.model,0x2c));
        auto posed=new Vec3[weights.length];
        foreach(clip;0..motionIds.length)
        {
            auto frequency=clip>=3 ? new ubyte[field.occupied.length] : null;
            auto motion=scene.loadMotion(clip);
            foreach(frame;0..16)
            {
                motion.evaluate(motion.duration*frame/16);
                skinVertices(scene.bind,weights,motion.pose,posed);
                auto local=motion.pose[bone].inverse();
                foreach(ref p;posed) { p=local.point(p); p[]-=socket[]; }
                field.includePose(posed,scene.character.triangles,frequency);
            }
            if(frequency.length) field.includeStrikeContact(frequency,16);
        }
        field.finish();
    }

    void apply(ref Mesh mesh)
    {
        // Seat the brow over the muzzle and flare the cheeks. Both pads move a
        // small distance toward the outside of their own socket.
        float angle=female ? -25f*PI/180 : 0;
        foreach(ref v;mesh.vertices)
        {
            auto p=v.position;
            if(helmet)
            {
                float x=p[0]-center[0], z=p[2]-center[2];
                v.position=[center[0]+x*cos(angle)-z*sin(angle)+0.16f,
                            1.18f*p[1],center[2]+x*sin(angle)+z*cos(angle)+0.06f];
            }
            else { v.position[1]+=left ? 0.035f : -0.035f; v.position[2]+=0.025f; }
        }
        field.conform(mesh,center,helmet,left);
        rebuildNormals(mesh);
        field.trim(mesh);
    }
}
