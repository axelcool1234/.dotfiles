-- workbench: title "Explore Lean terms"

-- workbench: card "Addition"
#check Nat.add

-- workbench: card "Two"
#check (2 : Nat)

-- workbench: card "Three"
#check (3 : Nat)

-- workbench: card "String length"
#check String.length

-- workbench: card "A string"
#check "Lean"

-- workbench: card "Dependent function"
#check fun (n : Nat) (i : Fin (n + 1)) => i

-- workbench: card "Map over a list"
#check List.map Nat.succ [1, 2, 3]

-- workbench: card "Print a line"
#check IO.println "Hello from Lean"

-- workbench: card "Map over an option"
#check Option.map

-- workbench: card "Successor"
#check Nat.succ

-- workbench: card "An optional value"
#check (some 2 : Option Nat)
