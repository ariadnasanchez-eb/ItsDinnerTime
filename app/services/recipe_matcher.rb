# Finds the best recipes for the ingredients a user has.
#
#   RecipeMatcher.call([ "chicken", "Tomatoes" ])
#   # => [ #<data Result recipe=..., matched_ingredients=[...], missing_lines=[...], total_lines=8>, ... ]
#
# How it works, in three steps:
#   1. PostgreSQL narrows down the candidate recipes (fast, but approximate).
#   2. Ruby checks every ingredient line of each candidate with IngredientMatcher
#      (precise) and works out what the user has and what is missing.
#   3. Ruby filters and ranks the recipes following ADR 0004 and keeps the first 20.
class RecipeMatcher
  LIMIT = 20

  # What we know about one recipe for this search:
  #   recipe:              the Recipe record
  #   matched_ingredients: the user ingredients this recipe uses, e.g. [ "chicken", "rice" ]
  #   missing_lines:       the raw ingredient lines the user does not have
  #   total_lines:         how many ingredient lines the recipe has
  Result = Data.define(:recipe, :matched_ingredients, :missing_lines, :total_lines) do
    # How many ingredient lines the user has: the ones they matched plus the pantry staples.
    def available_count
      total_lines - missing_lines.size
    end
  end

  def self.call(user_ingredients)
    new(user_ingredients).call
  end

  def initialize(user_ingredients)
    # Same normalization as the recipe side (ADR 0005): lowercase and singular, so
    # "Tomatoes" becomes "tomato". Blank entries and repeated ones are dropped.
    @user_ingredients = Array(user_ingredients).map { |text| IngredientParser.normalize(text) }.reject(&:empty?).uniq
  end

  def call
    # Nothing to search for: no results, and we do not even query the database.
    return [] if @user_ingredients.empty?

    # build_result returns nil for recipes that use none of the user ingredients,
    # and filter_map drops them. That is the filter of ADR 0004.
    results = candidate_recipes.filter_map { |recipe| build_result(recipe) }

    # Rank (ADR 0004) and keep only the best ones.
    results.sort_by { |result| ranking_key(result) }.first(LIMIT)
  end

  private

  # Step 1. Cheap filter in the database: recipes with at least one ingredient name
  # containing any of the user ingredients. It can include false positives
  # ("chicken broth" contains "chicken"), which build_result discards afterwards.
  def candidate_recipes
    # `%chicken%` means "contains chicken". sanitize_sql_like escapes any % or _ the user typed.
    patterns = @user_ingredients.map { |text| "%#{RecipeIngredient.sanitize_sql_like(text)}%" }
    recipe_ids = RecipeIngredient.where("name LIKE ANY (ARRAY[?])", patterns).distinct.pluck(:recipe_id)

    # includes loads all the ingredient lines of those recipes at once (not one query per recipe).
    Recipe.where(id: recipe_ids).includes(:recipe_ingredients)
  end

  # Step 2. Goes through each ingredient line of a recipe and decides if the user has it.
  # Returns nil when the recipe uses none of the user ingredients (it is not shown).
  def build_result(recipe)
    matched = []
    missing = []

    recipe.recipe_ingredients.sort_by(&:id).each do |line|
      # Which of the user ingredients does this line use? (the rules of IngredientMatcher)
      used = @user_ingredients.select { |text| IngredientMatcher.match?(text, line.name) }

      if used.any?
        # The user has it.
        matched.concat(used)
      elsif !IngredientMatcher.pantry_staple?(line.name)
        # The user did not type it and it is not a pantry staple: it is missing.
        # We keep the raw line ("1 (14 ounce) can diced tomatoes") to show it as written.
        missing << line.raw_text
      end
      # A pantry staple the user did not type is simply skipped: it is neither used nor missing.
    end

    # ADR 0004: a recipe must use at least one ingredient the user typed.
    # Pantry staples alone are not enough ("Ice water" must not appear for "chicken").
    return if matched.empty?

    Result.new(
      recipe: recipe,
      matched_ingredients: matched.uniq,
      missing_lines: missing,
      total_lines: recipe.recipe_ingredients.size
    )
  end

  # Step 3. ADR 0004. Ruby sorts arrays element by element, so this means:
  #   1. fewest missing ingredients first
  #   2. then most user ingredients used (negative so that "more" sorts first)
  #   3. then highest rating (negative for the same reason; no rating counts as 0)
  # The id only makes the order stable when everything else ties.
  def ranking_key(result)
    [ result.missing_lines.size, -result.matched_ingredients.size, -(result.recipe.ratings || 0), result.recipe.id ]
  end
end
