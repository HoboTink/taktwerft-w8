"""Render the W8 front panel with Blender Cycles. The build uses the finished JPEG.

blender --factory-startup -b -t 4 -P support/render_chassis.py -- /absolute/path/StudioSteel.jpg [scale] [samples]
Coordinates in this scene match the native editor in points, viewed straight on.
"""
import math
import sys
from pathlib import Path
import bpy
from mathutils import Vector

args = sys.argv[sys.argv.index("--") + 1:]
destination = str(Path(args[0]).resolve())
scale = float(args[1]) if len(args) > 1 else 2.0
samples = int(args[2]) if len(args) > 2 else 42
W, H, U = 1024, 726, .01
bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
scene.render.engine = "CYCLES"
scene.cycles.samples = samples
scene.cycles.use_denoising = True
scene.cycles.max_bounces = 5
scene.cycles.transparent_max_bounces = 1
scene.render.resolution_x = round(W * scale)
scene.render.resolution_y = round(H * scale)
scene.render.resolution_percentage = 100
scene.render.image_settings.file_format = "JPEG"
scene.render.image_settings.quality = 97
scene.view_settings.view_transform = "AgX"
world = bpy.data.worlds.new("Soft grey studio")
world.use_nodes = True
world.node_tree.nodes["Background"].inputs[0].default_value = (.43, .47, .53, 1)
world.node_tree.nodes["Background"].inputs[1].default_value = .65
scene.world = world

def material(name, rgb, metal, rough, brushed=False, powder=False):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    tree = m.node_tree
    shader = tree.nodes.get("Principled BSDF")
    shader.inputs["Base Color"].default_value = (*rgb, 1)
    shader.inputs["Metallic"].default_value = metal
    shader.inputs["Roughness"].default_value = rough
    if name in ("Charcoal powder coat", "Graphite gasket", "Recess inside vent"):
        shader.inputs["Specular IOR Level"].default_value = .20
    if brushed or powder:
        uv = tree.nodes.new("ShaderNodeTexCoord")
        stretch = tree.nodes.new("ShaderNodeVectorMath")
        stretch.operation = 'MULTIPLY'
        stretch.inputs[1].default_value = ((19, 2300, 5) if brushed else (1250, 480, 30))
        tree.links.new(uv.outputs["Generated"], stretch.inputs[0])
        noise = tree.nodes.new("ShaderNodeTexNoise")
        noise.inputs["Scale"].default_value = 1.0
        noise.inputs["Detail"].default_value = 1.4
        tree.links.new(stretch.outputs[0], noise.inputs["Vector"])
        ramp = tree.nodes.new("ShaderNodeValToRGB")
        ramp.color_ramp.elements[0].color = (max(.04,rough-.15),)*3+(1,)
        ramp.color_ramp.elements[1].color = (rough+.12,)*3+(1,)
        tree.links.new(noise.outputs['Fac'], ramp.inputs[0])
        tree.links.new(ramp.outputs[0],shader.inputs['Roughness'])
        albedo = tree.nodes.new("ShaderNodeValToRGB")
        albedo.color_ramp.elements[0].color = (*(a*.65 for a in rgb),1)
        albedo.color_ramp.elements[1].color = (*(min(1.,a*1.25) for a in rgb),1)
        tree.links.new(noise.outputs['Fac'],albedo.inputs[0])
        tree.links.new(albedo.outputs[0],shader.inputs["Base Color"])
        bump = tree.nodes.new('ShaderNodeBump')
        bump.inputs['Distance'].default_value = .00036 if brushed else .00065
        bump.inputs['Strength'].default_value = .15
        tree.links.new(noise.outputs['Fac'],bump.inputs['Height'])
        tree.links.new(bump.outputs[0],shader.inputs['Normal'])
        if brushed: shader.inputs["Anisotropic"].default_value = .48
    return m

steel=material("Directional brushed 304 steel",(.63,.655,.67),.89,.30,True)
blue=material("Midnight blue PVD steel",(.024,.046,.061),.87,.27,True)
edge=material("Chamfered polished nickel",(.73,.78,.79),.96,.21)
bronze=material("Dark brass fastener rim",(.35,.235,.105),.89,.32)
dark=material("Black anodized edge",(.016,.020,.023),.69,.31,True)
graphite=material("Charcoal powder coat",(.013,.017,.020),.42,.54,powder=True)
rubber=material("Graphite gasket",(.004,.005,.0065),.04,.72)
black=material("Recess inside vent",(.003,.004,.0045),.15,.64)
badge=material("Inset enamel plate",(.022,.025,.027),.68,.22)
scar=material("Hardened screw steel",(.25,.27,.29),.95,.25)
def xyz(x,y,z): return ((x-W/2)*U,(H/2-y)*U,z*U)
def bevel(obj,width,segments=3):
    if not width: return
    mod=obj.modifiers.new("Radiused tooling edge","BEVEL")
    mod.width=width*U;mod.segments=segments
    mod=obj.modifiers.new("Weighted face normals","WEIGHTED_NORMAL")
    mod.keep_sharp=True
def box(name,x,y,w,h,bottom,top,mat,rounding=1):
    bpy.ops.mesh.primitive_cube_add(size=1,location=xyz(x+w/2,y+h/2,(bottom+top)/2))
    obj=bpy.context.object; obj.name=name
    obj.dimensions=(w*U,h*U,(top-bottom)*U)
    bpy.ops.object.transform_apply(location=False,rotation=False,scale=True)
    obj.data.materials.append(mat)
    bevel(obj,rounding,4)
    return obj
def disc(name,x,y,r,bottom,top,mat,vertices=48):
    bpy.ops.mesh.primitive_cylinder_add(vertices=vertices,radius=r*U,depth=(top-bottom)*U,location=xyz(x,y,(bottom+top)/2))
    o=bpy.context.object; o.name=name; o.data.materials.append(mat); bevel(o,.26,3);return o

def screw(x,y,angle):
    # Real sockets and countersinks, including the six-sided broach in each head.
    disc("Countersunk washer",x,y,3.55,5.55,6.2,dark)
    disc("Turned screw rim",x,y,2.93,6.15,6.48,edge)
    disc("Socket head",x,y,2.55,6.35,6.67,scar)
    head=disc("Hex socket recess",x,y,1.35,6.60,6.71,black,6)
    head.rotation_euler.z=angle
def light(name,position,target,power,size,size_y,color):
    bpy.ops.object.light_add(type="AREA",location=position)
    obj=bpy.context.object;obj.name=name
    obj.rotation_euler=(Vector(target)-obj.location).to_track_quat('-Z','Y').to_euler()
    obj.data.shape="RECTANGLE";obj.data.size=size;obj.data.size_y=size_y
    obj.data.energy=power;obj.data.color=color

# Cabinet and steel skins. The black matrix insert and header plate overlap the
# formed edge of the chassis; the small gap between them is a separate gasket.
box("Cabinet perimeter", -3,-3,1030,732,-12,0,graphite,4.4)
box("Polished outer lip", 2,2,1020,722,-2,4.8,edge,3)
box("Top pressing",4.2,4.2,1015.6,717.6,-1,5.6,steel,2.8)
box("Header gasket",8,7,1008,71,4.8,6.7,rubber,1.3)
box("Petrol steel header",9.2,7.8,1005.6,68.5,5.0,8.7,blue,2.1)
box("Insignia bed",23,15,55,52,8.2,10.6,edge,1.4)
box("Inset enamel",24,16,53,50,9.1,11.0,badge,1.2)
box("W8 nameplate rim",856,17,133,45,8.5,10.4,edge,1.1)
box("W8 nameplate face",857.2,18.1,130.6,42.9,9.6,10.7,badge,.75)
for i in range(21):
    x=560+i*11
    box("Vent bevel",x,22.8,4.9,31.3,8.65,9.85,scar,.9)
    box("Vent shadow",x+.72,23.05,3.55,29.3,9.22,9.93,black,.65)
for x in (18,1006):
    for y in (88,712):
        screw(x,y,math.radians((x+y)%39))
# Layered edge strip creates a credible deep panel mouth in a purely front-on view.
box("Matrix gasket",11,162,1002,362,5.1,7.65,rubber,2.1)
box("Polished graphite matrix rim",12.35,163.25,999.3,359.35,5.6,8.9,dark,2.15)
box("Matrix inner shoulder",14.4,165.1,995.2,355.2,8.05,9.2,scar,.75)
box("Instrument matrix plate",15.6,166.2,992.8,352.6,8.5,9.34,graphite,.65)
# Recesses around the groups and the slender engraved lower-panel divider.
for group in range(4):
    left=204+group*198
    box("Four-step rubber carrier",left,244.4,192.5,252.5,9.15,10.27,black,.86)
for x in (357,681):
    box("Control bay parting line",x,90,.72,56,5.58,5.7,scar,.06)
box("Inspector parting line",524.7,535,.8,145,5.58,5.74,scar,.06)
box("Bottom engraving",25,687,974,.65,5.58,5.7,scar,.06)
# Fixed side flanges use a dark anodized finish and prevent the face from looking edgeless.
for x in (0,1019):
    box("Rolled case edge",x,5,5,716,1,6.55,dark,2.3)

light("Large overhead silk", (-1.8,.9,7.0), (0,0,0), 850, 8.3, 7.4,(1.0,.94,.86))
light("Cold edge strip", (5.3,.7,4.2),(1.8,0,0), 320,.68,10,(.76,.86,1.0))
light("Soft window reflection",(-4.8,4.4,5.3),(-1.1,.6,0),550,3.1,8.4,(.86,.94,1.0))
light("Lower reflection card",(1.9,-4.5,4.0),(1,-2.4,0),130,7.0,.78,(1,.83,.65))
bpy.ops.object.camera_add(location=(0,0,18))
camera=bpy.context.object; camera.rotation_euler=(0,0,0)
camera.data.type="ORTHO";camera.data.ortho_scale=W*U
scene.camera=camera
scene.render.filepath=destination
bpy.ops.render.render(write_still=True)
