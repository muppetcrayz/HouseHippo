import Foundation

enum GroceryCategory: String, Codable, CaseIterable {
    case produce = "Produce", meat = "Meat & Seafood", dairy = "Dairy & Eggs", bakery = "Bakery", frozen = "Frozen", pantry = "Pantry", drinks = "Drinks", household = "Household", other = "Other"
    static func normalizedName(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }
    static func suggest(for name: String) -> GroceryCategory {
        let normalized = normalizedName(name)
        let text = " " + normalized + " "
        // Specific product phrases take precedence over ingredients (e.g. peanut butter, chicken broth).
        let rules: [(GroceryCategory, [String])] = [
            (.household, [
                "dish soap", "dishwasher", "laundry", "detergent", "paper towels", "toilet paper", "trash bags",
                "garbage bags", "cat litter", "cat food", "dog food", "pet food", "pet treats", "dog treats",
                "cat treats", "toothpaste", "toothbrush", "toothbrushes", "floss", "mouthwash", "shampoo",
                "conditioner", "soap", "body wash", "deodorant", "razor", "razors", "shaving cream",
                "sponges", "sponge", "bleach", "disinfectant", "cleaning spray", "glass cleaner", "napkins",
                "tissues", "tissue", "aluminum foil", "tin foil", "plastic wrap", "parchment paper", "ziplock",
                "ziploc", "sandwich bags", "freezer bags", "batteries", "light bulbs", "diapers", "wipes",
                "sunscreen", "cotton balls"
            ]),
            (.frozen, [
                "frozen", "ice cream", "ice cubes", "popsicle", "popsicles", "sorbet", "gelato",
                "ice pops"
            ]),
            (.pantry, ["canned", "cans", "tinned"]),
            (.produce, [
                "bell pepper", "bell peppers", "red pepper", "red peppers", "green pepper", "green peppers", "yellow pepper",
                "yellow peppers", "orange pepper", "orange peppers", "green beans", "green bean", "string beans", "snow peas",
                "snap peas", "sugar snap peas", "fresh dates"
            ]),
            (.pantry, [
                "peanut butter", "almond butter", "cashew butter", "sunflower butter", "apple butter", "coconut milk", "coconut cream",
                "cream of mushroom", "cream of chicken", "chicken broth", "beef broth", "vegetable broth", "chicken stock", "beef stock",
                "vegetable stock", "bone broth", "fish sauce", "oyster sauce", "clam chowder", "tuna packets", "canned",
                "cans", "tinned", "tomato sauce", "tomato paste", "pasta sauce", "tomato puree", "sun dried tomatoes",
                "olive oil", "cooking oil", "vegetable oil", "canola oil", "avocado oil", "sesame oil", "coconut oil",
                "rice", "pasta", "noodle", "noodles", "spaghetti", "penne", "macaroni",
                "ramen", "flour", "sugar", "salt", "pepper", "spice", "spices",
                "seasoning", "cereal", "oats", "oatmeal", "granola", "cracker", "crackers",
                "chips", "pretzels", "popcorn", "honey", "jam", "jelly", "marmalade",
                "beans", "lentils", "chickpeas", "nuts", "almonds", "walnuts", "pecans",
                "cashews", "peanuts", "pistachios", "seeds", "raisins", "dried fruit", "dates",
                "vinegar", "baking powder", "baking soda", "yeast", "cornstarch", "cocoa", "chocolate",
                "vanilla extract", "maple syrup", "syrup", "soup", "salad dressing", "mayonnaise", "mayo",
                "mustard", "ketchup", "hot sauce", "soy sauce", "salsa", "pesto", "tahini",
                "olives", "pickles", "relish", "quinoa", "couscous", "barley", "breadcrumbs",
                "bread crumbs", "panko", "applesauce", "cookies", "biscuits", "protein bars", "granola bars"
            ]),
            (.dairy, [
                "milk", "eggs", "egg", "cheese", "yogurt", "yoghurt", "butter",
                "cream", "half and half", "half half", "sour cream", "kefir", "cheddar", "mozzarella",
                "parmesan", "feta", "ricotta", "brie", "gouda", "cottage cheese", "cream cheese",
                "buttermilk", "margarine", "ghee"
            ]),
            (.meat, [
                "chicken", "beef", "pork", "turkey", "bacon", "sausage", "sausages",
                "ham", "steak", "steaks", "salmon", "tuna", "fish", "shrimp",
                "prawn", "prawns", "ground meat", "ground chuck", "lamb", "veal", "duck",
                "ribs", "brisket", "meatballs", "pepperoni", "salami", "prosciutto", "hot dogs",
                "deli meat", "cod", "haddock", "halibut", "tilapia", "trout", "sardines",
                "anchovies", "crab", "lobster", "scallops", "mussels", "clams", "oysters"
            ]),
            (.bakery, [
                "bread", "bagel", "bagels", "bun", "buns", "roll", "rolls",
                "tortilla", "tortillas", "pita", "croissant", "croissants", "muffin", "muffins",
                "english muffins", "sourdough", "baguette", "baguettes", "ciabatta", "focaccia", "naan",
                "flatbread", "wraps", "brioche", "donut", "donuts", "doughnut", "doughnuts",
                "scone", "scones", "cake", "cupcakes"
            ]),
            (.drinks, [
                "coffee", "tea", "juice", "soda", "water", "seltzer", "sparkling water",
                "lemonade", "kombucha", "iced tea", "cider", "sports drink", "sports drinks", "energy drink",
                "energy drinks", "coconut water", "beer", "wine"
            ]),
            (.produce, [
                "apple", "apples", "banana", "bananas", "orange", "oranges", "lemon",
                "lemons", "lime", "limes", "grape", "grapes", "berries", "strawberry",
                "strawberries", "blueberry", "blueberries", "raspberry", "raspberries", "blackberry", "blackberries",
                "cranberries", "avocado", "avocados", "tomato", "tomatoes", "potato", "potatoes",
                "sweet potato", "sweet potatoes", "onion", "onions", "scallion", "scallions", "green onions",
                "shallot", "shallots", "leek", "leeks", "garlic", "carrot", "carrots",
                "lettuce", "romaine", "arugula", "spinach", "kale", "broccoli", "broccolini",
                "cauliflower", "cucumber", "cucumbers", "zucchini", "courgette", "squash", "eggplant",
                "aubergine", "celery", "mushroom", "mushrooms", "peppers", "jalapeno", "jalapenos",
                "cabbage", "asparagus", "brussels sprouts", "beet", "beets", "beetroot", "radish",
                "radishes", "turnip", "turnips", "parsnip", "parsnips", "fennel", "artichoke",
                "artichokes", "bok choy", "chard", "collard greens", "salad", "salad mix", "mixed greens",
                "spring mix", "sprouts", "corn", "peas", "edamame", "okra", "pumpkin",
                "yam", "yams", "peach", "peaches", "pear", "pears", "plum",
                "plums", "nectarine", "nectarines", "apricot", "apricots", "cherry", "cherries",
                "melon", "watermelon", "cantaloupe", "honeydew", "pineapple", "mango", "mangoes",
                "mangos", "kiwi", "kiwis", "papaya", "pomegranate", "grapefruit", "clementine",
                "clementines", "tangerine", "tangerines", "mandarin", "mandarins", "coconut", "cilantro",
                "coriander", "parsley", "basil", "ginger", "mint", "dill", "rosemary",
                "thyme", "sage", "chives"
            ])
        ]
        return rules.first(where: { _, phrases in phrases.contains { text.contains(" " + $0 + " ") } })?.0 ?? .other
    }
}

struct GroceryItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var checked = false
    var categoryOverride: GroceryCategory?
    var deletedAt: Date?
    var category: GroceryCategory { categoryOverride ?? GroceryCategory.suggest(for: name) }
    static func legacyLine(_ text: String) -> (name: String, checked: Bool)? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("- ") || value.hasPrefix("* ") || value.hasPrefix("• ") { value.removeFirst(2) }
        let checked = value.lowercased().hasPrefix("[x]") || value.hasPrefix("☑") || value.hasPrefix("✅")
        if value.hasPrefix("[ ]") || value.lowercased().hasPrefix("[x]") { value.removeFirst(3) }
        else if value.hasPrefix("☑") || value.hasPrefix("☐") || value.hasPrefix("✅") { value.removeFirst() }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : (value, checked)
    }
}
