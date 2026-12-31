# Makes the three translucency test meshes: closed, triangulated, with separate
# UV islands.  blender -b --factory-startup --python translucency_meshes.py -- <output file>
import bpy, bmesh, math, struct, base64, sys, os
from mathutils import noise, Vector
OUT=sys.argv[sys.argv.index("--")+1]
def reset():
    bpy.ops.object.select_all(action="SELECT"); bpy.ops.object.delete()
def active(): return bpy.context.view_layer.objects.active
def remesh(o,voxel,tris):
    o.data.remesh_voxel_size=voxel; bpy.ops.object.voxel_remesh()
    m=o.modifiers.new("s","SMOOTH"); m.factor=.5; m.iterations=4; bpy.ops.object.modifier_apply(modifier="s")
    n=sum(len(p.vertices)-2 for p in o.data.polygons)
    if n>tris:
        m=o.modifiers.new("d","DECIMATE"); m.ratio=tris/n; bpy.ops.object.modifier_apply(modifier="d")
def join():
    bpy.ops.object.select_all(action="SELECT"); bpy.ops.object.join(); return active()
def unwrap(o,angle):
    bpy.ops.object.mode_set(mode="EDIT"); bpy.ops.mesh.select_all(action="SELECT")
    bpy.ops.mesh.quads_convert_to_tris(); bpy.ops.mesh.normals_make_consistent(inside=False)
    bpy.ops.uv.smart_project(angle_limit=math.radians(angle),island_margin=.02); bpy.ops.object.mode_set(mode="OBJECT")
def candle():
    bpy.ops.mesh.primitive_cylinder_add(vertices=48,radius=1,depth=5,location=(0,0,2.5)); o=active()
    for a,l,r in((.3,1.6,.16),(1.4,2.6,.2),(2.6,1.2,.15),(3.9,2.1,.18),(5.2,.9,.17)):
        bpy.ops.mesh.primitive_uv_sphere_add(segments=16,ring_count=10,radius=r,location=(math.cos(a),math.sin(a),5-l)); active().scale=(1,1,1.6)
        bpy.ops.mesh.primitive_cylinder_add(vertices=16,radius=r*.8,depth=l,location=(math.cos(a),math.sin(a),5-l/2))
    o=join(); bpy.ops.object.transform_apply(location=True,rotation=True,scale=True)
    remesh(o,.07,7000)
    for v in o.data.vertices: # melted hollow round the wick
        d=math.hypot(v.co.x,v.co.y)
        if v.co.z>4.6 and d<.85: v.co.z-=.45*(1-(d/.85)**2)
    return o
def leaf():
    n,k=48,24; bm=bmesh.new(); g=[]
    for i in range(n+1):
        t=i/n; w=1.35*math.sin(math.pi*t**.8)**.9+.02
        row=[]
        for j in range(k+1):
            s=j/k*2-1; x=s*w; y=t*5-2.5
            z=.35*math.sin(t*2.6)-.18*abs(s)*w+.05*math.sin(t*40+abs(s)*6)*abs(s)
            row.append((Vector((x,y,z)),abs(s),t))
        g.append(row)
    top=[[bm.verts.new(p+Vector((0,0,.03+.12*max(0,1-a*9)*(1-t)+.02*max(0,math.cos(t*60-a*14))**6*(1-a)))) for p,a,t in r] for r in g]
    bot=[[bm.verts.new(p-Vector((0,0,.03+.1*max(0,1-a*9)*(1-t)))) for p,a,t in r] for r in g]
    for i in range(n):
        for j in range(k):
            bm.faces.new((top[i][j],top[i][j+1],top[i+1][j+1],top[i+1][j])); bm.faces.new((bot[i][j],bot[i+1][j],bot[i+1][j+1],bot[i][j+1]))
    for i in range(n):
        for j in(0,k): bm.faces.new((top[i][j],top[i+1][j],bot[i+1][j],bot[i][j]))
    for j in range(k):
        for i in(0,n): bm.faces.new((top[i][j],top[i][j+1],bot[i][j+1],bot[i][j]))
    m=bpy.data.meshes.new("leaf"); bmesh.ops.recalc_face_normals(bm,faces=bm.faces); bm.to_mesh(m); o=bpy.data.objects.new("leaf",m); bpy.context.collection.objects.link(o); bpy.context.view_layer.objects.active=o; o.select_set(True); return o
def statue():
    bpy.ops.mesh.primitive_monkey_add(size=3.4,location=(0,0,3.6)); bpy.ops.object.modifier_add(type="SUBSURF"); active().modifiers[-1].levels=2; bpy.ops.object.modifier_apply(modifier=active().modifiers[-1].name)
    bpy.ops.mesh.primitive_cylinder_add(vertices=32,radius=.75,depth=2.2,location=(0,.2,1.6))
    bpy.ops.mesh.primitive_cube_add(size=1,location=(0,.2,.35)); active().scale=(2.6,2.4,.7)
    o=join(); bpy.ops.object.transform_apply(location=True,rotation=True,scale=True); remesh(o,.06,12000); return o
lines=[]
for name,make,angle in(("Candle",candle,66),("Leaf",leaf,66),("Statue",statue,60)):
    reset(); o=make(); unwrap(o,angle); m=o.data; m.calc_loop_triangles()
    e=bmesh.new(); e.from_mesh(m); openEdges=sum(1 for x in e.edges if len(x.link_faces)!=2); vol=e.calc_volume(signed=True); e.free()
    uv=m.uv_layers.active.data; ids={}; uvs=[]; f=bytearray()
    for t in m.loop_triangles:
        for l,v in zip(t.loops,t.vertices):
            c=uv[l].uv; key=(round(c.x*65535),round((1-c.y)*65535))
            if key not in ids: ids[key]=len(uvs); uvs.append(key)
            f+=struct.pack("<HH",v,ids[key])
    d=struct.pack("<III",len(m.vertices),len(uvs),len(m.loop_triangles))
    for v in m.vertices: d+=struct.pack("<fff",v.co.x,v.co.z,-v.co.y) # Blender's up is z
    for u in uvs: d+=struct.pack("<HH",*[max(0,min(65535,q)) for q in u])
    d+=bytes(f); print("MESH",name,len(m.vertices),"verts",len(uvs),"uvs",len(m.loop_triangles),"tris; bad edges",openEdges,"volume %.2f"%vol)
    lines.append("--@@MESH "+name+"\n"+base64.b64encode(d).decode()+"\n")
open(OUT,"w",newline="\n").write("".join(lines))
