# Annotate

A small macOS app for marking up images: red rectangles, red arrows, and crop.
It also adds an Annotate button to Finder's preview panel, next to Rotate Left.

## Install

1. Install Apple's command line tools, if the Mac does not have them yet:

   ```sh
   xcode-select --install
   ```

2. Download the code and build it:

   ```sh
   git clone https://github.com/sherpalabsio/annotate.git
   cd annotate
   ./build.sh
   ```

   This puts `Annotate.app` in `~/Applications` and registers the Finder button.

3. Turn the Finder button on: select an image in Finder, click More... in the preview panel,
   then Customize..., and switch on Annotate.

4. The first click on the button asks to let Annotate control Finder. Click OK. The app uses
   this only to find out which image is selected.

You can also open any image with right click, Open With, Annotate.

## Use

| Key | Action |
|-----|--------|
| V, R, A, C | Select, rectangle, arrow, crop |
| 1, 2 | Thin or thick line |
| Shift while drawing | Straight arrow, square rectangle |
| Click a shape | Pick it to move or resize it |
| Option-drag, Cmd+D | Copy the picked shape |
| Arrow keys | Nudge the picked shape, Shift for bigger steps |
| Delete | Remove the picked shape |
| Return, Esc | Apply or cancel the crop |
| Cmd+Z, Shift+Cmd+Z | Undo, redo |
| Cmd+S | Save into the same file |
| Cmd+C | Copy the image |

Save writes the changes into the original file, the same way Preview's Markup does.
