module contact;

import mesh : Vec3;
import std.algorithm : min, max;

private Vec3 subtract(Vec3 a,Vec3 b) { Vec3 v; v[]=a[]-b[]; return v; }
private float dot(Vec3 a,Vec3 b) { return a[0]*b[0]+a[1]*b[1]+a[2]*b[2]; }
private Vec3 cross(Vec3 a,Vec3 b)
{
    return [a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0]];
}

private struct Triangle
{
    Vec3[3] p;
    Vec3 low, high;
    this(const(Vec3)[] vertices,const(ushort)[] indices)
    {
        foreach (j; 0..3) p[j]=vertices[indices[j]];
        foreach (j; 0..3)
        {
            low[j]=min(p[0][j],p[1][j],p[2][j]);
            high[j]=max(p[0][j],p[1][j],p[2][j]);
        }
    }

    bool overlaps(Vec3 lo,Vec3 hi) const
    {
        foreach (j; 0..3) if (high[j]<lo[j] || low[j]>hi[j]) return false;
        return true;
    }

    bool pierced(Vec3 a,Vec3 b) const
    {
        auto e1=subtract(p[1],p[0]), e2=subtract(p[2],p[0]), d=subtract(b,a);
        auto h=cross(d,e2);
        auto det=dot(e1,h);
        if (det>-1e-10f && det<1e-10f) return false;
        auto s=subtract(a,p[0]);
        float u=dot(s,h)/det;
        if (u<0 || u>1) return false;
        auto q=cross(s,e1);
        auto v=dot(d,q)/det;
        if (v<0 || u+v>1) return false;
        auto t=dot(e2,q)/det;
        return t>1e-5f && t<0.99999f;
    }

    bool crosses(ref const Triangle other) const
    {
        if (!overlaps(other.low,other.high)) return false;
        foreach (i; 0..3)
        {
            auto j=(i+1)%3;
            if (pierced(other.p[i],other.p[j]) || other.pierced(p[i],p[j])) return true;
        }
        return false;
    }
}

// Build the tree once in bind space. Each frame refits its boxes to posed triangles.
class BodySurface
{
    private struct Node { Vec3 low,high; size_t start,end,left,right; }
    private Node[] nodes;
    private size_t[] order;
    private Triangle[] faces;

    this(const(Vec3)[] bind,const(ushort)[] indices)
    {
        faces.length=order.length=indices.length/3;
        foreach (i,ref f; faces)
        {
            order[i]=i;
            f=Triangle(bind,indices[3*i..3*i+3]);
        }
        if (faces.length) build(0,faces.length);
    }

    private size_t build(size_t start,size_t end)
    {
        import std.algorithm : sort;
        auto id=nodes.length;
        Node node;
        node.start=start; node.end=end;
        node.low=faces[order[start]].low; node.high=faces[order[start]].high;
        foreach (i; order[start..end]) foreach (j; 0..3)
        {
            node.low[j]=min(node.low[j],faces[i].low[j]);
            node.high[j]=max(node.high[j],faces[i].high[j]);
        }
        nodes~=node;
        if (end-start>8)
        {
            int k=0;
            foreach (j; 1..3) if (node.high[j]-node.low[j]>node.high[k]-node.low[k]) k=j;
            order[start..end].sort!((a,b) => faces[a].low[k]+faces[a].high[k]<faces[b].low[k]+faces[b].high[k]);
            auto mid=start+(end-start)/2;
            auto left=build(start,mid),right=build(mid,end);
            nodes[id].left=left; nodes[id].right=right;
        }
        return id;
    }

    void update(const(Vec3)[] vertices,const(ushort)[] indices)
    {
        foreach (i,ref f; faces) f=Triangle(vertices,indices[3*i..3*i+3]);
        foreach_reverse (ref node; nodes)
        {
            if (node.left)
                foreach (j; 0..3)
                {
                    node.low[j]=min(nodes[node.left].low[j],nodes[node.right].low[j]);
                    node.high[j]=max(nodes[node.left].high[j],nodes[node.right].high[j]);
                }
            else
            {
                node.low=faces[order[node.start]].low;
                node.high=faces[order[node.start]].high;
                foreach (i; order[node.start+1..node.end]) foreach (j; 0..3)
                {
                    node.low[j]=min(node.low[j],faces[i].low[j]);
                    node.high[j]=max(node.high[j],faces[i].high[j]);
                }
            }
        }
    }

    private bool visit(size_t id,ref const Triangle face) const
    {
        auto n=nodes[id];
        if (!face.overlaps(n.low,n.high)) return false;
        if (n.left) return visit(n.left,face) || visit(n.right,face);
        foreach (i; order[n.start..n.end]) if (face.crosses(faces[i])) return true;
        return false;
    }

    bool crosses(const(Vec3)[] vertices,const(ushort)[] indices) const
    {
        auto face=Triangle(vertices,indices);
        return nodes.length && visit(0,face);
    }
}
