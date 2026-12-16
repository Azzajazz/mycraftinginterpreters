import os

for dirpath, dirnames, filenames in os.walk("test"):
    for filename in filenames:
        if ".gdn" in filename:
            continue

        lox_path = os.path.join(dirpath, filename)
        gdn_path, _ = os.path.splitext(lox_path)
        gdn_path = gdn_path + ".gdn"

        with open(gdn_path, "w") as f:
            f.write(
                "#command\n"
                + "l:\n"
                + f"b24:./mycraftinginterpreters\n"
                + f"b{len(lox_path)}:{lox_path}\n"
            )

            if dirpath.endswith("scanning"):
                f.write("b9:-lex-only\n")
            elif dirpath.endswith("expressions"):
                f.write("b10:-expr-mode\n")
                if lox_path.endswith("parse.lox"):
                    f.write("b11:-parse-only\n" + "b9:-ast-dump\n")

            f.write("lend\n")
