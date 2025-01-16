import random
import keyboard 
import time 

dice_dict = {
    1 : ("┌─────────┐",
         "│         │",
         "│    ●    │",
         "│         │",
         "└─────────┘"),
    
    2 : ("┌─────────┐",
         "│         │",
         "│  ●   ●  │",
         "│         │",
         "└─────────┘"),
    
    3 : ("┌─────────┐",
         "│         │",
         "│ ●  ●  ● │",
         "│         │",
         "└─────────┘"),
          
    4 : ("┌─────────┐",
         "│  ●   ●  │",
         "│         │",
         "│  ●   ●  │",
         "└─────────┘"),
         
    5 : ("┌─────────┐",
         "│  ●   ●  │",
         "│    ●    │",
         "│  ●   ●  │",
         "└─────────┘"),
    
    6 : ("┌─────────┐",
         "│  ●   ●  │",
         "│  ●   ●  │",
         "│  ●   ●  │",
         "└─────────┘")}

dice_no = int(input("Enter Number of Dices: "))
pattern = input("Horizontal or Vertical dice printing? (h/v): ").lower()

def roll_dice(num_dice, pattern):
    dice = [random.randint(1,6) for _ in range(num_dice)]
    
    if pattern == "h":
        for a in range(5):
            for i in dice:
                print(dice_dict.get(i)[a], end="")
            print()
    elif pattern == "v":
        for i in range(num_dice):
            for a in dice_dict.get(dice[i]):
                print(a)
    else:
        print("Invalid input.")

print("\nInitial roll:")
roll_dice(dice_no, pattern)

print("\nPress a to roll again, or 'q' to quit")


while True:
    if keyboard.is_pressed('q'):
        print("\nThanks for playing!")
        break
    elif keyboard.is_pressed('a'):
        print("\nRolling again...")
        time.sleep(0.3)
        roll_dice(dice_no, pattern)
        print("\nPress a to roll again, or 'q' to quit")