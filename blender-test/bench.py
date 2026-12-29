import bpy, sys, time, math, random

out, engine = sys.argv[sys.argv.index("--") + 1:][:2]  # engine: cycles | eevee
random.seed(1)
bpy.ops.wm.read_factory_settings(use_empty=True)
sc = bpy.context.scene

def mat(name, rgb, rough, metal=0.0):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (*rgb, 1)
    b.inputs["Roughness"].default_value = rough
    b.inputs["Metallic"].default_value = metal
    return m

mats = [mat("a", (0.6, 0.1, 0.05), 0.4), mat("b", (0.7, 0.5, 0.2), 0.25, 1.0), mat("c", (0.2, 0.3, 0.5), 0.6)]

bpy.ops.mesh.primitive_plane_add(size=60)
bpy.context.object.data.materials.append(mat("g", (0.35, 0.28, 0.18), 0.9))

# 60 objects of about 32k faces each
bpy.ops.mesh.primitive_monkey_add()
base = bpy.context.object
mod = base.modifiers.new("s", "SUBSURF")
mod.levels = mod.render_levels = 3
for i in range(60):
    o = base.copy()
    o.data = base.data.copy()
    o.data.materials.clear()
    o.data.materials.append(mats[i % 3])
    o.location = ((i % 10) * 2.2 - 10, (i // 10) * 2.4 - 4, 1)
    o.rotation_euler = (0, 0, random.uniform(-0.6, 0.6))
    sc.collection.objects.link(o)
bpy.data.objects.remove(base)

sun = bpy.data.objects.new("sun", bpy.data.lights.new("sun", "SUN"))
sun.data.energy = 3
sun.rotation_euler = (math.radians(50), 0, math.radians(35))
sc.collection.objects.link(sun)
for x in (-8, 8):
    a = bpy.data.objects.new("area", bpy.data.lights.new("area", "AREA"))
    a.data.energy = 600
    a.data.size = 4
    a.location = (x, -6, 6)
    a.rotation_euler = (math.radians(55), 0, math.radians(x * 4))
    sc.collection.objects.link(a)

w = bpy.data.worlds.new("w")
w.use_nodes = True
w.node_tree.nodes["Background"].inputs["Color"].default_value = (0.4, 0.55, 0.8, 1)
sc.world = w

cam = bpy.data.objects.new("cam", bpy.data.cameras.new("cam"))
cam.location = (0, -19, 9)
cam.rotation_euler = (math.radians(68), 0, 0)
cam.data.lens = 40
sc.collection.objects.link(cam)
sc.camera = cam

sc.render.resolution_x, sc.render.resolution_y = 1920, 1080
sc.render.image_settings.file_format = "PNG"

def render(label):
    sc.render.filepath = f"{out}/{label}.png"
    t = time.time()
    bpy.ops.render.render(write_still=True)
    print(f"BENCH {label}: {time.time() - t:.1f} s", flush=True)

if engine == "eevee":
    sc.render.engine = "BLENDER_EEVEE"
    sc.eevee.taa_render_samples = 64
    render("eevee_first")
    sc.frame_set(2)
    render("eevee_warm")
    import gpu
    print("BENCH gpu:", gpu.platform.renderer_get(), "/", gpu.platform.backend_type_get())
else:
    sc.render.engine = "CYCLES"
    sc.cycles.device = "CPU"
    sc.cycles.samples = 64
    sc.cycles.use_denoising = True
    render("cycles_cpu")
