import Testing


/// Code in several languages, with the places where the names in it are defined.
struct LanguageSample: CustomTestStringConvertible {
    var language: String
    var files: [String: String]
    /// From "file:line|name", for the last such name in the line, to "file:line".
    var uses: [(String, String)]
    var testDescription: String { language }

    static let all = [
        LanguageSample(language: "Swift", files: ["Shop.swift": #"""
        struct Shop {
            func total(_ state: State) {
                guard let first = items.first(where: {
                          $0.isOpen
                      }),
                      let second = first.next else { return }
                print(first, second)
                guard
                    let third = second.next
                else { return }
                if let fourth = third.next,
                   let fifth = fourth.next {
                    print("\(fifth) of \(open(third))")
                }
                switch state {
                case let .busy(count, sum):
                    print(count + sum)
                case .idle(let one):
                    print(one)
                }
                print(fifth)
            }
            func open(_ data: Int) -> Int { data }
        }
        """#, "Other.swift": """
        struct Other {
            let second = 1, fifth = 2
        }
        """], uses: [
            ("Shop.swift:7|first", "Shop.swift:3"), ("Shop.swift:7|second", "Shop.swift:6"),
            ("Shop.swift:13|third", "Shop.swift:9"), ("Shop.swift:13|fifth", "Shop.swift:12"),
            ("Shop.swift:13|open", "Shop.swift:23"), ("Shop.swift:17|sum", "Shop.swift:16"),
            ("Shop.swift:17|count", "Shop.swift:16"), ("Shop.swift:19|one", "Shop.swift:18"),
        ]),
        LanguageSample(language: "React", files: ["Card.tsx": """
        /**
         * Wraps the class Shop for the page.
         */
        export class Shop {}
        export function Card(props: Props) {
          const {
            size,
            color: tint,
            ...rest
          } = props;
          const shop = new Shop();
          return draw(`${size}px ${shop.name(tint)}`, rest);
        }
        """, "Row.tsx": """
        export function Row({
          size,
          color: tint = "red",
          ...rest
        }: RowProps) {
          return draw(size, tint, rest);
        }
        export const Cell = ({
          size, color,
        }) => {
          if (size) {
            return draw(size, color);
          }
        };
        export function List({
          size,
        }: {
          size: number;
        }) {
          return draw(size);
        }
        """, "other.ts": """
        export class Other {
          size = 1;
          tint = 2;
          color = 3;
        }
        """], uses: [
            ("Row.tsx:6|size", "Row.tsx:2"), ("Row.tsx:6|tint", "Row.tsx:3"), ("Row.tsx:6|rest", "Row.tsx:4"),
            ("Row.tsx:12|size", "Row.tsx:9"), ("Row.tsx:12|color", "Row.tsx:9"), ("Row.tsx:20|size", "Row.tsx:16"),
            ("Card.tsx:11|Shop", "Card.tsx:4"), ("Card.tsx:12|size", "Card.tsx:7"), ("Card.tsx:12|tint", "Card.tsx:8"),
            ("Card.tsx:12|rest", "Card.tsx:9"), ("Card.tsx:12|shop", "Card.tsx:11"),
        ]),
        LanguageSample(language: "Names that are keywords elsewhere", files: ["A.java": """
        class A {
            int size(int data, int record) {
                return data.count + record;
            }
        }
        """, "a.go": """
        func size(ref int, match int) int {
        \treturn ref + match
        }
        """, "a.py": """
        def size(end, module):
            \"""The def end of all.\"""
            return f"{end}px" + module
        """, "a.sh": """
        LIMIT=1
        echo "$LIMIT of ${LIMIT}"
        """], uses: [
            ("A.java:3|data", "A.java:2"), ("A.java:3|record", "A.java:2"), ("a.go:2|ref", "a.go:1"), ("a.go:2|match", "a.go:1"),
            ("a.py:3|end", "a.py:1"), ("a.py:3|module", "a.py:1"), ("a.sh:2|LIMIT", "a.sh:1"),
        ]),
        LanguageSample(language: "TypeScript", files: ["shop.ts": """
        export interface Item {
          price: number;
        }
        export const LIMIT = 10;
        export class Shop {
          private items: Item[] = [];
          total(rate: number): number {
            const sum = this.items.map((item) => item.price * rate);
            return this.scale(sum, LIMIT);
          }
          scale(value: number[], by: number) {
            return value.length * by;
          }
        }
        export const openShop = (name: string) => {
          return new Shop(name);
        };
        """, "main.tsx": """
        import { openShop } from "./shop";
        function start(options) {
          const { size } = options;
          return openShop(size);
        }
        """], uses: [
            ("shop.ts:6|Item", "shop.ts:1"), ("shop.ts:8|items", "shop.ts:6"), ("shop.ts:8|price", "shop.ts:2"),
            ("shop.ts:8|item", "shop.ts:8"), ("shop.ts:8|rate", "shop.ts:7"), ("shop.ts:9|scale", "shop.ts:11"),
            ("shop.ts:9|sum", "shop.ts:8"), ("shop.ts:9|LIMIT", "shop.ts:4"), ("shop.ts:12|value", "shop.ts:11"),
            ("shop.ts:16|Shop", "shop.ts:5"), ("shop.ts:16|name", "shop.ts:15"), ("main.tsx:4|openShop", "shop.ts:15"),
            ("main.tsx:4|size", "main.tsx:3"), ("main.tsx:3|options", "main.tsx:2"),
        ]),
        LanguageSample(language: "Python", files: ["shop.py": """
        LIMIT = 10

        class Shop:
            size: int = 3

            def __init__(self, name):
                self.name = name

            def total(self, items, rate=1):
                result = 0
                for item in items:
                    result += item * rate
                return min(result, LIMIT)

        def open_shop(name):
            shop = Shop(name)
            shop.total([1])
            return shop.name
        """, "main.py": """
        import shop
        print(shop.open_shop("a").size)
        """], uses: [
            ("shop.py:7|name", "shop.py:6"), ("shop.py:12|item", "shop.py:11"), ("shop.py:12|rate", "shop.py:9"),
            ("shop.py:13|result", "shop.py:10"), ("shop.py:13|LIMIT", "shop.py:1"), ("shop.py:16|Shop", "shop.py:3"),
            ("shop.py:17|total", "shop.py:9"), ("shop.py:18|name", "shop.py:7"), ("main.py:2|open_shop", "shop.py:15"),
            ("main.py:2|size", "shop.py:4"),
        ]),
        LanguageSample(language: "Go", files: ["shop.go": """
        package shop

        const (
        \tLimit = 10
        )

        type Shop struct {
        \tName string
        }

        func (s *Shop) Total(items []int, rate int) int {
        \tsum := 0
        \tfor _, item := range items {
        \t\tsum += item * rate
        \t}
        \treturn min(sum, Limit)
        }

        func Open(name string) *Shop {
        \tshop := &Shop{Name: name}
        \tshop.Total(nil, 1)
        \treturn shop
        }
        """], uses: [
            ("shop.go:14|item", "shop.go:13"), ("shop.go:14|rate", "shop.go:11"), ("shop.go:16|sum", "shop.go:12"),
            ("shop.go:16|Limit", "shop.go:4"), ("shop.go:20|Shop", "shop.go:7"), ("shop.go:20|name", "shop.go:19"),
            ("shop.go:20|Name", "shop.go:8"), ("shop.go:21|Total", "shop.go:11"), ("shop.go:22|shop", "shop.go:20"),
        ]),
        LanguageSample(language: "Rust", files: ["shop.rs": """
        pub const LIMIT: u32 = 10;
        pub enum State {
            Idle,
            Busy(u32),
        }
        pub struct Shop {
            pub name: String,
        }
        impl Shop {
            pub fn total(&self, items: &[u32], rate: u32) -> u32 {
                let mut sum = 0;
                for item in items { sum += item * rate; }
                items.iter().map(|one| one + LIMIT);
                sum
            }
        }
        fn open(name: String) -> State {
            let shop = Shop { name };
            if let Some(first) = shop.name.chars().next() { print(first); }
            State::Busy(shop.total(&[], 1))
        }
        """], uses: [
            ("shop.rs:12|item", "shop.rs:12"), ("shop.rs:12|rate", "shop.rs:10"), ("shop.rs:13|one", "shop.rs:13"),
            ("shop.rs:13|LIMIT", "shop.rs:1"), ("shop.rs:14|sum", "shop.rs:11"), ("shop.rs:18|Shop", "shop.rs:6"),
            ("shop.rs:19|name", "shop.rs:7"), ("shop.rs:19|first", "shop.rs:19"), ("shop.rs:20|Busy", "shop.rs:4"),
            ("shop.rs:20|total", "shop.rs:10"),
        ]),
        LanguageSample(language: "Java", files: ["Shop.java": """
        public class Shop extends Base {
            private static final int LIMIT = 10;
            private List<Item> items = new ArrayList<>();

            public int total(int rate, Item other) {
                int sum = 0;
                for (Item item : items) {
                    sum += item.price(rate * sum);
                }
                items.forEach(x -> print(x));
                return Math.min(sum, LIMIT);
            }
        }
        """, "Item.java": """
        public class Item {
            enum Size { SMALL, LARGE }
            public int price(int rate) {
                return rate;
            }
        }
        """], uses: [
            ("Shop.java:3|items", "Shop.java:3"), ("Shop.java:7|Item", "Item.java:1"), ("Shop.java:8|item", "Shop.java:7"),
            ("Shop.java:8|price", "Item.java:3"), ("Shop.java:8|rate", "Shop.java:5"), ("Shop.java:8|sum", "Shop.java:6"),
            ("Shop.java:10|x", "Shop.java:10"), ("Shop.java:11|LIMIT", "Shop.java:2"), ("Item.java:4|rate", "Item.java:3"),
        ]),
        LanguageSample(language: "C#", files: ["Shop.cs": """
        namespace Shops
        {
            public class Shop
            {
                public string Name { get; set; }
                public int Total(int rate)
                {
                    var sum = rate;
                    return Scale(sum) + Name.Length;
                }
                private int Scale(int value) => value * 2;
            }
        }
        """], uses: [
            ("Shop.cs:8|rate", "Shop.cs:6"), ("Shop.cs:9|Scale", "Shop.cs:11"), ("Shop.cs:9|sum", "Shop.cs:8"),
            ("Shop.cs:9|Name", "Shop.cs:5"), ("Shop.cs:11|value", "Shop.cs:11"),
        ]),
        LanguageSample(language: "C and C++", files: ["shop.h": """
        #define LIMIT 10
        typedef struct {
            int size;
        } Box;
        class Shop {
        public:
            int total(int rate);
            int count;
        };
        int open_shop(const char *name);
        """, "shop.cpp": """
        #include "shop.h"
        int Shop::total(int rate) {
            int sum = rate * count;
            return sum + LIMIT;
        }
        int open_shop(const char *name)
        {
            Box box;
            Shop *shop = make(name);
            return shop->total(box.size);
        }
        """], uses: [
            ("shop.cpp:3|rate", "shop.cpp:2"), ("shop.cpp:3|count", "shop.h:8"), ("shop.cpp:4|sum", "shop.cpp:3"),
            ("shop.cpp:4|LIMIT", "shop.h:1"), ("shop.cpp:8|Box", "shop.h:4"), ("shop.cpp:9|Shop", "shop.h:5"),
            ("shop.cpp:9|name", "shop.cpp:6"), ("shop.cpp:10|total", "shop.cpp:2"), ("shop.cpp:10|box", "shop.cpp:8"),
            ("shop.cpp:10|size", "shop.h:3"), ("shop.h:10|open_shop", "shop.cpp:6"),
        ]),
        LanguageSample(language: "Kotlin", files: ["Shop.kt": """
        class Shop(val name: String) {
            private val items = listOf(1)
            fun total(rate: Int): Int {
                val sum = items.sumOf { item -> item * rate }
                return sum.twice()
            }
        }
        fun Int.twice() = this * 2
        """], uses: [
            ("Shop.kt:4|items", "Shop.kt:2"), ("Shop.kt:4|item", "Shop.kt:4"), ("Shop.kt:4|rate", "Shop.kt:3"),
            ("Shop.kt:5|sum", "Shop.kt:4"), ("Shop.kt:5|twice", "Shop.kt:8"),
        ]),
        LanguageSample(language: "Ruby", files: ["shop.rb": """
        class Shop
          LIMIT = 10
          def initialize(name)
            @name = name
          end
          def total(items)
            sum = items.map { |item| item.price }
            [sum, LIMIT, @name]
          end
        end
        Shop.new("a").total([])
        """], uses: [
            ("shop.rb:4|name", "shop.rb:3"), ("shop.rb:7|item", "shop.rb:7"), ("shop.rb:7|items", "shop.rb:6"),
            ("shop.rb:8|sum", "shop.rb:7"), ("shop.rb:8|LIMIT", "shop.rb:2"), ("shop.rb:11|total", "shop.rb:6"),
            ("shop.rb:11|Shop", "shop.rb:1"),
        ]),
        LanguageSample(language: "PHP", files: ["Shop.php": """
        <?php
        class Shop {
            private int $size = 1;
            public function total(array $items, int $rate) {
                $sum = 0;
                foreach ($items as $item) { $sum += $item * $rate; }
                return $this->scale($sum) + $this->size;
            }
            function scale($value) { return $value; }
        }
        """], uses: [
            ("Shop.php:6|items", "Shop.php:4"), ("Shop.php:6|item", "Shop.php:6"), ("Shop.php:6|rate", "Shop.php:4"),
            ("Shop.php:7|sum", "Shop.php:5"), ("Shop.php:7|scale", "Shop.php:9"), ("Shop.php:7|size", "Shop.php:3"),
        ]),
        LanguageSample(language: "GDScript", files: ["player.gd": """
        class_name Player
        signal died
        const SPEED = 5
        @onready var sprite = $Sprite
        func move(delta: float):
            var step = delta * SPEED
            sprite.position += step
            died.emit()
            jump()
        func jump():
            pass
        """], uses: [
            ("player.gd:6|delta", "player.gd:5"), ("player.gd:6|SPEED", "player.gd:3"), ("player.gd:7|sprite", "player.gd:4"),
            ("player.gd:7|step", "player.gd:6"), ("player.gd:8|died", "player.gd:2"), ("player.gd:9|jump", "player.gd:10"),
        ]),
        LanguageSample(language: "Shell", files: ["run.sh": """
        LIMIT=10
        build() {
          local target=$1
          echo $target $LIMIT
        }
        build all
        """], uses: [
            ("run.sh:4|target", "run.sh:3"), ("run.sh:4|LIMIT", "run.sh:1"), ("run.sh:6|build", "run.sh:2"),
        ]),
        LanguageSample(language: "A language without rules", files: ["shop.vx": """
        const limit = 10
        fn open(name string) {
            total := scale(name)
            return total + limit
        }
        fn scale(value int) {
        }
        """], uses: [
            ("shop.vx:3|scale", "shop.vx:6"), ("shop.vx:3|name", "shop.vx:2"), ("shop.vx:4|total", "shop.vx:3"),
            ("shop.vx:4|limit", "shop.vx:1"),
        ]),
    ]
}
