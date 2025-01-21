# Dice Roller

A fun and interactive command-line dice rolling program that displays ASCII art dice patterns. Roll multiple dice simultaneously and display them either horizontally or vertically!

## Features
- Roll multiple dice simultaneously
- Choose between horizontal or vertical display patterns
- ASCII art representation of dice faces
- Interactive rolling with keyboard controls
- Clean and visually appealing dice designs

## Requirements
```
pip install keyboard
```

The script requires the following Python packages:
- `random` (built-in)
- `keyboard`
- `time` (built-in)

## ASCII Characters Used
The dice patterns use the following ASCII box-drawing characters:

| Character | Unicode |
|-----------|---------|
| ┌         | U+250C  |
| ┐         | U+2510  |
| └         | U+2514  |
| ┘         | U+2518  |
| │         | U+2502  |
| ─         | U+2500  |
| ●         | U+25CF  |

## Usage

1. Run the script:
```bash
python dice_roller.py
```

2. When prompted:
   - Enter the number of dice you want to roll
   - Choose display pattern:
     - `h` for horizontal display
     - `v` for vertical display

3. Controls:
   - Press `a` to roll again
   - Press `q` to quit the program

## Display Examples

### Horizontal Display (h)
```
┌─────────┐┌─────────┐
│  ●   ●  ││    ●    │
│    ●    ││         │
│  ●   ●  ││         │
└─────────┘└─────────┘
```

### Vertical Display (v)
```
┌─────────┐
│  ●   ●  │
│    ●    │
│  ●   ●  │
└─────────┘
┌─────────┐
│    ●    │
│         │
│         │
└─────────┘
```

## How It Works
- The program uses ASCII characters to create visual representations of dice
- Each die face is stored as a tuple of strings in a dictionary
- Random numbers are generated to determine dice values
- The display pattern determines how multiple dice are arranged in the output

## Controls Explained
- `a`: Roll the dice again - generates new random values
- `q`: Quit the program gracefully
- After each roll, the program waits for your next input

## Error Handling
- Invalid pattern inputs (anything other than 'h' or 'v') will display an error message
- Number of dice must be a valid integer

## Contributing
Feel free to contribute to this project by:
- Adding new dice patterns
- Implementing new display options
- Improving the user interface
- Fixing bugs or improving code efficiency