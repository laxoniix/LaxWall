"""Finder layout. Keep the signed bundle free of Finder metadata."""
import os

base = os.environ["LAXWALL_WORK"]
app = base + "/build/LaxWall.app"
files = [app]
symlinks = {"Applications": "/Applications"}
format = "UDZO"
size = "24m"
background = base + "/install.png"
window_rect = ((220, 180), (640, 384))
icon_size = 112
text_size = 14
icon_locations = {"LaxWall.app": (155, 195), "Applications": (485, 195)}
icon = app + "/Contents/Resources/LaxWall.icns"
show_icon_preview = True
