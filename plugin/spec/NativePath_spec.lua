local NativePath = require 'NativePath'

describe("native import paths", function()
    local originalWin
    before_each(function() originalWin = _G.WIN_ENV end)
    after_each(function() _G.WIN_ENV = originalWin end)

    it("normalizes drive and UNC paths without changing case or Unicode", function()
        _G.WIN_ENV = true
        assert.are.equal([[D:\照片\A.nef]], NativePath.fromInput("D:/照片/A.nef"))
        assert.are.equal([[\\server\share\A.nef]], NativePath.fromInput("//server/share/A.nef"))
        assert.are.equal([[D:\照片\A.nef]], NativePath.fromInput([[D:\照片\A.nef]]))
    end)

    it("preserves non-Windows paths", function()
        _G.WIN_ENV = false
        assert.are.equal("/Volumes/照片/A.nef", NativePath.fromInput("/Volumes/照片/A.nef"))
    end)

    it("rejects missing or empty paths", function()
        assert.has_error(function() NativePath.fromInput(nil) end)
        assert.has_error(function() NativePath.fromInput(1) end)
        assert.has_error(function() NativePath.fromInput("") end)
    end)
end)
