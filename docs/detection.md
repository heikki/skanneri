# Photo detection

The app finds each photo and its tilt in the 75 dpi preview.

- Vision gives a rough box. Then the app fits a straight line to each paper edge, and to the edge of the picture inside a white frame. A logo, a note or a torn part touches only a few points of an edge, and the fit ignores those points.
- The tilt comes from the picture edges when the app finds a frame on at least three sides. If not, the tilt comes from the paper edges.
- Vision misses a photo whose white paper lies over the page edge on the white lid. So the app also looks inside the album page with the area outside it painted dark.
- Vision can find one box around several photos. A box that holds two or more photos, which fill most of it, gives way to those photos.
- Two photos that touch can give one box around both and a box for only one of them. When a light seam of two photo borders runs between the parts, the app makes a box for the other photo too.
- The scanner paints a white frame of about 2 mm on the edges of the image. The preview hides it, but the detection uses it.
- A dark photo on a dark page can stay unfound. Draw its box by hand.

The **Rajaus** slider sets how close the boxes go: from 1 mm inside the picture, through the picture edge and the paper edge, to 5 mm of page around the paper. A box that you changed by hand does not follow the slider.
